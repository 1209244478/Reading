//! V3 投屏协议栈：DLNA (SSDP + SOAP AVTransport) 与 WrzCast (UDP 发现 + TCP 逐行 JSON)。
//! 全部基于 std::net 手写，不引入第三方网络库，保持内核轻量与跨平台一致。
//!
//! 线程模型：所有网络操作在 Rust 内部线程执行，Dart 侧通过 FFI 同步调用
//! 「启动扫描 / 获取设备快照 / 发送指令 / 停止」；状态存在全局 Mutex 中。

use crate::error::CoreError;
use serde::{Deserialize, Serialize};
use std::io::{BufRead, BufReader, Read, Seek, Write};
use std::net::{IpAddr, SocketAddr, TcpListener, TcpStream, UdpSocket};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Duration;

// ─────────────────────────────────────────────────────────────
// 通用数据结构
// ─────────────────────────────────────────────────────────────

/// 发现到的投屏设备（DLNA 与 WrzCast 统一表示）。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct CastDevice {
    /// 稳定 key（DLNA 用 UDN，WrzCast 用 id）
    pub id: String,
    pub name: String,
    pub host: String,
    /// WrzCast TCP 控制端口；DLNA 为 0
    pub port: u16,
    /// 协议标识："dlna" / "wrzcast"
    pub protocol: String,
    /// DLNA 的 AVTransport 控制 URL
    pub control_url: String,
}

/// 播放状态（统一 DLNA 与 WrzCast 命名）。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PlaybackInfo {
    pub position_ms: i64,
    pub duration_ms: i64,
    pub state: String,
}

/// 全局投屏会话状态。
struct CastSession {
    devices: Vec<CastDevice>,
    /// 当前投屏目标
    target: Option<CastDevice>,
    /// 当前协议
    protocol: String,
    /// 播放中的 URI（DLNA/WrzCast 共用）
    uri: String,
    /// 接收端名称（本设备作为 WrzCast 接收端时对外宣告）
    receiver_name: String,
    /// 接收端设备 ID
    receiver_id: String,
    /// 接收端状态
    receiver_state: String,
    receiver_uri: String,
    receiver_position_ms: i64,
    receiver_duration_ms: i64,
    /// 扫描/接收线程控制
    scan_stop: Arc<AtomicBool>,
    scan_thread: Option<JoinHandle<()>>,
    receiver_stop: Arc<AtomicBool>,
    receiver_threads: Vec<JoinHandle<()>>,
    /// WrzCast TCP 写端（发送端复用连接）
    wrz_writer: Option<TcpStream>,
    /// DLNA MediaRenderer 接收端端口（0 表示未启动）
    dlna_port: u16,
    /// DLNA 接收端设备 UUID（不含 uuid: 前缀）
    dlna_udn: String,
    /// DLNA 描述文档地址，供 UI 显示
    dlna_location: String,
}

impl Default for CastSession {
    fn default() -> Self {
        Self {
            devices: Vec::new(),
            target: None,
            protocol: String::new(),
            uri: String::new(),
            receiver_name: "妙妙小工具".to_string(),
            receiver_id: uuid_like(),
            receiver_state: "STOPPED".to_string(),
            receiver_uri: String::new(),
            receiver_position_ms: 0,
            receiver_duration_ms: 0,
            scan_stop: Arc::new(AtomicBool::new(false)),
            scan_thread: None,
            receiver_stop: Arc::new(AtomicBool::new(false)),
            receiver_threads: Vec::new(),
            wrz_writer: None,
            dlna_port: 0,
            dlna_udn: uuid_like(),
            dlna_location: String::new(),
        }
    }
}

static SESSION: Mutex<Option<CastSession>> = Mutex::new(None);

fn with_session<T>(f: impl FnOnce(&mut CastSession) -> T) -> Result<T, CoreError> {
    let mut guard = SESSION.lock().map_err(|_| {
        CoreError::Io(std::io::Error::other("投屏会话锁被污染"))
    })?;
    if guard.is_none() {
        *guard = Some(CastSession::default());
    }
    Ok(f(guard.as_mut().unwrap()))
}

/// 生成简单 UUID v4 风格字符串（无外部依赖）。
fn uuid_like() -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let pid = std::process::id() as u128;
    format!("{:08x}-{:04x}-4{:03x}-{:08x}",
        now as u64,
        pid & 0xffff,
        (now >> 32) & 0xfff,
        (now >> 64) as u64,
    )
}

// ─────────────────────────────────────────────────────────────
// IP / HTTP 工具
// ─────────────────────────────────────────────────────────────

fn local_ip() -> Result<IpAddr, CoreError> {
    let socket = UdpSocket::bind("0.0.0.0:0")?;
    socket.connect("223.5.5.5:80")?;
    let addr = socket.local_addr()?;
    match addr.ip() {
        IpAddr::V4(v4) if !v4.is_loopback() => Ok(IpAddr::V4(v4)),
        _ => Err(CoreError::Io(std::io::Error::new(
            std::io::ErrorKind::NotFound,
            "未找到局域网 IP",
        ))),
    }
}

/// UDP 广播/组播探测 socket。
///
/// 关键：std 的 `UdpSocket::bind` 不会设置 SO_BROADCAST，Android/Linux 上向
/// 255.255.255.255 / 192.168.x.255 发包会直接返回 EACCES（原应用 Java 侧
/// 显式调用了 `setBroadcast(true)`）。这里用 socket2 打开并设置广播选项。
fn broadcast_socket(port: u16) -> Result<UdpSocket, CoreError> {
    use socket2::{Domain, Protocol, Socket, Type};
    let sock = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
    sock.set_broadcast(true)?;
    sock.set_reuse_address(true)?;
    // 明确组播出口网卡，避免 Android 默认走蜂窝网卡导致 SSDP 包发不出去。
    if let Ok(IpAddr::V4(v4)) = local_ip() {
        let _ = sock.set_multicast_if_v4(&v4);
    }
    let addr: socket2::SockAddr =
        SocketAddr::from((std::net::Ipv4Addr::UNSPECIFIED, port)).into();
    sock.bind(&addr)?;
    Ok(sock.into())
}

/// 枚举所有网卡的广播地址 + 受限广播地址，避免 UDP 选路拿到蜂窝 IP 时
/// 只向蜂窝网段发探测包（原应用 WrzCastDiscovery.getBroadcastAddresses 同款策略）。
fn broadcast_targets() -> Vec<IpAddr> {
    let mut result = vec![IpAddr::V4(std::net::Ipv4Addr::BROADCAST)];
    // 从本机 IP 推导 /24 广播地址
    if let Ok(IpAddr::V4(v4)) = local_ip() {
        let octets = v4.octets();
        let dir_broadcast = IpAddr::V4(std::net::Ipv4Addr::new(
            octets[0], octets[1], octets[2], 255,
        ));
        if !result.contains(&dir_broadcast) {
            result.push(dir_broadcast);
        }
    }
    // 遍历所有 up 且非回环网卡，追加其广播地址。
    // 标准库没有枚举网卡的 API，读取 /proc/net/route + /proc/net/fib_trie
    // 在 Android 上不可靠，这里退化为常见私网段的定向广播，覆盖绝大多数
    // 家庭/办公路由器场景（192.168.x.x、10.x.x.x、172.16-31.x.x）。
    if let Ok(IpAddr::V4(v4)) = local_ip() {
        let o = v4.octets();
        let candidates = match (o[0], o[1]) {
            (192, 168) => vec![IpAddr::V4(std::net::Ipv4Addr::new(192, 168, o[2], 255))],
            (10, _) => vec![IpAddr::V4(std::net::Ipv4Addr::new(10, o[1], o[2], 255))],
            (172, n) if (16..=31).contains(&n) => {
                vec![IpAddr::V4(std::net::Ipv4Addr::new(172, n, o[2], 255))]
            }
            _ => Vec::new(),
        };
        for c in candidates {
            if !result.contains(&c) {
                result.push(c);
            }
        }
    }
    result
}

fn find_xml_attr(text: &str, tag: &str, attr: &str) -> Option<String> {
    let lower = text.to_lowercase();
    let tag_lower = tag.to_lowercase();
    let attr_lower = attr.to_lowercase();
    let pos = lower.find(&tag_lower)?;
    let rest = &text[pos..];
    let end = rest.find('>')?;
    let opening = &rest[..end];
    let a_pos = opening.to_lowercase().find(&attr_lower)?;
    let after = &opening[a_pos + attr_lower.len()..];
    let eq = after.find('=')?;
    let value = after[eq + 1..].trim_start();
    let quote = value.chars().next()?;
    if quote != '"' && quote != '\'' {
        return None;
    }
    let inner = &value[quote.len_utf8()..];
    let close = inner.find(quote)?;
    Some(inner[..close].to_string())
}

fn xml_escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&apos;")
}

// ─────────────────────────────────────────────────────────────
// DLNA：SSDP 发现 + SOAP AVTransport
// ─────────────────────────────────────────────────────────────

/// 发送一次 SSDP M-SEARCH，返回发现的 MediaRenderer 设备。
pub fn dlna_discover(timeout_ms: u64) -> Result<Vec<CastDevice>, CoreError> {
    // 必须用带 SO_BROADCAST 的 socket：std 的 UdpSocket::bind 在 Android 上
    // 向广播地址发包会返回 EACCES，导致搜索不到任何设备。
    let socket = broadcast_socket(0)?;
    socket.set_read_timeout(Some(Duration::from_millis(400)))?;
    socket.set_write_timeout(Some(Duration::from_millis(400)))?;

    let search = "M-SEARCH * HTTP/1.1\r\n\
                  HOST: 239.255.255.250:1900\r\n\
                  MAN: \"ssdp:discover\"\r\n\
                  MX: 2\r\n\
                  ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\
                  \r\n";
    // SSDP 标准是组播 239.255.255.250；同时向定向广播补发，兼容不转发组播的路由器。
    let mut targets = broadcast_targets();
    let multicast = IpAddr::V4(std::net::Ipv4Addr::new(239, 255, 255, 250));
    if !targets.contains(&multicast) {
        targets.push(multicast);
    }
    for target in targets {
        let _ = socket.send_to(search.as_bytes(), SocketAddr::new(target, 1900));
    }

    let mut devices = Vec::new();
    let deadline = std::time::Instant::now() + Duration::from_millis(timeout_ms);
    while std::time::Instant::now() < deadline {
        let mut buf = [0u8; 8192];
        let (n, from) = match socket.recv_from(&mut buf) {
            Ok(v) => v,
            Err(_) => continue,
        };
        let response = String::from_utf8_lossy(&buf[..n]);
        if !response.to_ascii_lowercase().contains("urn:schemas-upnp-org:device:mediarenderer") {
            continue;
        }
        let location = response.lines()
            .find(|l| l.to_ascii_lowercase().starts_with("location:"))
            .and_then(|l| l.split_once(':'))
            .map(|(_, v)| v.trim().to_string());
        if let Some(location) = location {
            if let Ok(device) = fetch_renderer_description(&location) {
                if !devices.iter().any(|d: &CastDevice| d.id == device.id) {
                    devices.push(device);
                }
            }
        }
        let _ = from;
    }
    Ok(devices)
}

/// 拉取设备描述 XML，提取 UDN / 名称 / AVTransport controlURL。
fn fetch_renderer_description(location: &str) -> Result<CastDevice, CoreError> {
    let url = req_simple(location, 1500)?;
    let (status_line, headers, body) = parse_http_response(&url);
    if !status_line.contains("200") {
        return Err(CoreError::Io(std::io::Error::new(
            std::io::ErrorKind::Other,
            format!("设备描述返回 {status_line}"),
        )));
    }
    let base = location
        .trim_start_matches("http://")
        .split('/')
        .next()
        .unwrap_or("");
    let udn = find_xml_attr(&body, "UDN", "")
        .or_else(|| extract_tag_text(&body, "UDN"))
        .unwrap_or_else(|| location.to_string());
    let name = extract_tag_text(&body, "friendlyName")
        .unwrap_or_else(|| "DLNA 设备".to_string());
    let control_url = find_control_url(&body, "AVTransport")
        .or_else(|| find_control_url(&body, "avtransport"))
        .unwrap_or_default();
    let full_control = if control_url.starts_with("http://") {
        control_url
    } else if !control_url.is_empty() {
        format!("http://{base}{}", if control_url.starts_with('/') { control_url } else { format!("/{control_url}") })
    } else {
        String::new()
    };
    let _ = headers;
    if full_control.is_empty() {
        return Err(CoreError::Io(std::io::Error::new(
            std::io::ErrorKind::NotFound,
            "设备不提供 AVTransport 服务",
        )));
    }
    Ok(CastDevice {
        id: udn,
        name,
        host: base.to_string(),
        port: 0,
        protocol: "dlna".to_string(),
        control_url: full_control,
    })
}

fn extract_tag_text(xml: &str, tag: &str) -> Option<String> {
    let lower = xml.to_lowercase();
    let t = tag.to_lowercase();
    let start = lower.find(&format!("<{t}"))?;
    let after = &xml[start..];
    let gt = after.find('>')?;
    let close_tag = format!("</{t}>");
    let end = after.to_lowercase().find(&close_tag)?;
    Some(after[gt + 1..end].trim().to_string())
}

fn find_control_url(xml: &str, service_type: &str) -> Option<String> {
    let lower = xml.to_lowercase();
    let needle = service_type.to_lowercase();
    let mut search_from = 0;
    while let Some(rel) = lower[search_from..].find(&needle) {
        let pos = search_from + rel;
        let window = &xml[pos..(pos + 800).min(xml.len())];
        if let Some(url) = extract_tag_text(window, "controlURL") {
            return Some(url);
        }
        search_from = pos + needle.len();
    }
    None
}

fn parse_http_response(raw: &str) -> (String, Vec<String>, String) {
    let mut parts = raw.splitn(2, "\r\n\r\n");
    let head = parts.next().unwrap_or("");
    let body = parts.next().unwrap_or("").to_string();
    let mut lines = head.lines();
    let status = lines.next().unwrap_or("").to_string();
    let headers: Vec<String> = lines.map(|s| s.to_string()).collect();
    (status, headers, body)
}

fn req_simple(url: &str, timeout_ms: u64) -> Result<String, CoreError> {
    let rest = url.strip_prefix("http://").ok_or_else(|| {
        CoreError::Io(std::io::Error::new(std::io::ErrorKind::InvalidInput, "仅支持 http URL"))
    })?;
    let (authority, path) = rest.split_once('/').unwrap_or((rest, ""));
    let addr: SocketAddr = if authority.contains(':') {
        authority.parse().map_err(|_| {
            CoreError::Io(std::io::Error::new(std::io::ErrorKind::InvalidInput, "无效地址"))
        })?
    } else {
        SocketAddr::new(authority.parse().map_err(|_| {
            CoreError::Io(std::io::Error::new(std::io::ErrorKind::InvalidInput, "无效主机"))
        })?, 80)
    };
    let mut stream = TcpStream::connect_timeout(&addr, Duration::from_millis(timeout_ms))?;
    stream.set_read_timeout(Some(Duration::from_millis(timeout_ms)))?;
    let request = format!(
        "GET /{path} HTTP/1.1\r\nHost: {authority}\r\nConnection: close\r\n\r\n"
    );
    stream.write_all(request.as_bytes())?;
    let mut response = String::new();
    stream.read_to_string(&mut response)?;
    Ok(response)
}

/// 调用 AVTransport SOAP 动作。
fn soap_action(control_url: &str, action: &str, args: &[(&str, &str)]) -> Result<String, CoreError> {
    let rest = control_url.strip_prefix("http://").ok_or_else(|| {
        CoreError::Io(std::io::Error::new(std::io::ErrorKind::InvalidInput, "仅支持 http controlURL"))
    })?;
    let (authority, path) = rest.split_once('/').unwrap_or((rest, ""));
    let addr: SocketAddr = if authority.contains(':') {
        authority.parse().map_err(|_| {
            CoreError::Io(std::io::Error::new(std::io::ErrorKind::InvalidInput, "无效地址"))
        })?
    } else {
        SocketAddr::new(authority.parse().map_err(|_| {
            CoreError::Io(std::io::Error::new(std::io::ErrorKind::InvalidInput, "无效主机"))
        })?, 80)
    };
    let mut stream = TcpStream::connect_timeout(&addr, Duration::from_millis(2500))?;
    stream.set_read_timeout(Some(Duration::from_millis(3000)))?;

    let args_xml: String = args.iter()
        .map(|(k, v)| format!("<{k}>{}</{k}>", xml_escape(v)))
        .collect();
    let body = format!(
        "<?xml version=\"1.0\"?>\r\n\
         <s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" \
         s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">\
         <s:Body>\
         <u:{action} xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\">\
         <InstanceID>0</InstanceID>{args_xml}\
         </u:{action}>\
         </s:Body></s:Envelope>"
    );
    let request = format!(
        "POST /{path} HTTP/1.1\r\n\
         Host: {authority}\r\n\
         Content-Type: text/xml; charset=\"utf-8\"\r\n\
         SOAPACTION: \"urn:schemas-upnp-org:service:AVTransport:1#{action}\"\r\n\
         Content-Length: {}\r\n\
         Connection: close\r\n\r\n{}",
        body.len(), body
    );
    stream.write_all(request.as_bytes())?;
    let mut response = String::new();
    stream.read_to_string(&mut response)?;
    Ok(response)
}

// ─────────────────────────────────────────────────────────────
// WrzCast：协议常量、发现、TCP 控制
// ─────────────────────────────────────────────────────────────

const WRZ_DISCOVERY_PORT: u16 = 47890;
const WRZ_CONTROL_PORT: u16 = 47891;
const WRZ_PROTOCOL: &str = "WrzCast";
const WRZ_VERSION: i32 = 1;

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
struct WrzMessage {
    #[serde(default)] msg_type: String,
    #[serde(default)] protocol: String,
    #[serde(default)] version: i32,
    #[serde(default)] id: String,
    #[serde(default)] name: String,
    #[serde(default)] port: u16,
    #[serde(default)] request_id: String,
    #[serde(default)] success: bool,
    #[serde(default)] message: String,
    #[serde(default)] uri: String,
    #[serde(default)] title: String,
    #[serde(default)] caster: String,
    #[serde(default)] position: i64,
    #[serde(default)] state: String,
    #[serde(default)] duration: i64,
}

// serde 字段重命名：Java 用的是 camelCase 字段名
#[allow(non_snake_case)]
mod wrz_serde_hack {
    // 说明：上面结构体字段用 snake_case 命名，但通过 serde rename 映射到 Java 协议字段。
    // 由于 #[serde(rename_all)] 需写在结构体上，实际重命名在此模块外的结构体定义处完成。
}

pub fn wrz_discover(timeout_ms: u64) -> Result<Vec<CastDevice>, CoreError> {
    let local_id = with_session(|s| s.receiver_id.clone())?;
    let socket = broadcast_socket(0)?;
    socket.set_read_timeout(Some(Duration::from_millis(300)))?;
    socket.set_write_timeout(Some(Duration::from_millis(300)))?;

    let discover = WrzMessage {
        msg_type: "discover".into(),
        protocol: WRZ_PROTOCOL.into(),
        version: WRZ_VERSION,
        ..Default::default()
    };
    let payload = serde_json::to_vec(&wrz_to_json_value(&discover))?;
    for target in broadcast_targets() {
        let _ = socket.send_to(&payload, SocketAddr::new(target, WRZ_DISCOVERY_PORT));
    }

    let mut devices = Vec::new();
    let deadline = std::time::Instant::now() + Duration::from_millis(timeout_ms);
    while std::time::Instant::now() < deadline {
        let mut buf = [0u8; 2048];
        let (n, from) = match socket.recv_from(&mut buf) {
            Ok(v) => v,
            Err(_) => continue,
        };
        let value: serde_json::Value = match serde_json::from_slice(&buf[..n]) {
            Ok(v) => v,
            Err(_) => continue,
        };
        let msg = json_to_wrz(&value);
        if msg.msg_type != "announce" || msg.protocol != WRZ_PROTOCOL || msg.port == 0 {
            continue;
        }
        if msg.id == local_id {
            continue; // 过滤本机接收端
        }
        let host = from.ip().to_string();
        let id = if msg.id.is_empty() { host.clone() } else { msg.id.clone() };
        let name = if msg.name.is_empty() { host.clone() } else { msg.name.clone() };
        let device = CastDevice {
            id,
            name,
            host,
            port: msg.port,
            protocol: "wrzcast".into(),
            control_url: String::new(),
        };
        if !devices.iter().any(|d: &CastDevice| d.id == device.id) {
            devices.push(device);
        }
    }
    Ok(devices)
}

/// WrzMessage → serde_json::Value，字段名映射到 Java 协议的 camelCase。
fn wrz_to_json_value(m: &WrzMessage) -> serde_json::Value {
    use serde_json::json;
    let mut v = json!({
        "type": m.msg_type,
        "protocol": m.protocol,
        "version": m.version,
    });
    let obj = v.as_object_mut().unwrap();
    if !m.id.is_empty() { obj.insert("id".into(), json!(m.id)); }
    if !m.name.is_empty() { obj.insert("name".into(), json!(m.name)); }
    if m.port > 0 { obj.insert("port".into(), json!(m.port)); }
    if !m.request_id.is_empty() { obj.insert("requestId".into(), json!(m.request_id)); }
    if m.success { obj.insert("success".into(), json!(true)); }
    if !m.message.is_empty() { obj.insert("message".into(), json!(m.message)); }
    if !m.uri.is_empty() { obj.insert("uri".into(), json!(m.uri)); }
    if !m.title.is_empty() { obj.insert("title".into(), json!(m.title)); }
    if !m.caster.is_empty() { obj.insert("caster".into(), json!(m.caster)); }
    if m.position != 0 { obj.insert("position".into(), json!(m.position)); }
    if !m.state.is_empty() { obj.insert("state".into(), json!(m.state)); }
    if m.duration != 0 { obj.insert("duration".into(), json!(m.duration)); }
    v
}

fn json_to_wrz(v: &serde_json::Value) -> WrzMessage {
    let s = |k: &str| v.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string();
    WrzMessage {
        msg_type: s("type"),
        protocol: s("protocol"),
        version: v.get("version").and_then(|x| x.as_i64()).unwrap_or(0) as i32,
        id: s("id"),
        name: s("name"),
        port: v.get("port").and_then(|x| x.as_u64()).unwrap_or(0) as u16,
        request_id: s("requestId"),
        success: v.get("success").and_then(|x| x.as_bool()).unwrap_or(false),
        message: s("message"),
        uri: s("uri"),
        title: s("title"),
        caster: s("caster"),
        position: v.get("position").and_then(|x| x.as_i64()).unwrap_or(0),
        state: s("state"),
        duration: v.get("duration").and_then(|x| x.as_i64()).unwrap_or(0),
    }
}

// ─────────────────────────────────────────────────────────────
// 投屏控制（发送端）
// ─────────────────────────────────────────────────────────────

/// 设置当前投屏目标（设备列表中的某一台）。
pub fn select_target(device_id: &str) -> Result<(), CoreError> {
    with_session(|s| {
        s.target = s.devices.iter().find(|d| d.id == device_id).cloned();
        if let Some(ref t) = s.target {
            s.protocol = t.protocol.clone();
        }
        Ok::<(), CoreError>(())
    })?
}

/// 开始投屏。uri 通常是本地 HTTP 流服务地址。
pub fn cast_uri(uri: &str, title: &str, position_ms: i64) -> Result<(), CoreError> {
    let (target, protocol) = with_session(|s| {
        let t = s.target.clone().ok_or_else(|| {
            CoreError::Io(std::io::Error::new(std::io::ErrorKind::NotFound, "未选择投屏设备"))
        })?;
        let p = t.protocol.clone();
        s.uri = uri.to_string();
        Ok::<_, CoreError>((t, p))
    })??;

    if protocol == "dlna" {
        let args = [
            ("CurrentURI", uri),
            ("CurrentURIMetaData", &format!(
                "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\">\
                 <item><dc:title xmlns:dc=\"http://purl.org/dc/elements/1.1/\">{}</dc:title>\
                 <res protocolInfo=\"http-get:*:video/mp4:*\"></res></item></DIDL-Lite>",
                xml_escape(title),
            )),
        ];
        soap_action(&target.control_url, "SetAVTransportURI", &args)?;
        if position_ms > 0 {
            let pos = format!("{:02}:{:02}:{:02}",
                position_ms / 3_600_000,
                (position_ms / 60_000) % 60,
                (position_ms / 1000) % 60,
            );
            soap_action(&target.control_url, "Seek", &[("Unit", "REL_TIME"), ("Target", &pos)])?;
        }
        soap_action(&target.control_url, "Play", &[("Speed", "1")])?;
    } else {
        wrz_request("load", position_ms, Some(uri), Some(title))?;
        wrz_request("play", 0, None, None)?;
    }
    Ok::<(), CoreError>(())
}

pub fn cast_play() -> Result<(), CoreError> {
    let protocol = with_session(|s| s.protocol.clone())?;
    if protocol == "dlna" {
        let url = target_control_url()?;
        soap_action(&url, "Play", &[("Speed", "1")])?;
    } else {
        wrz_request("play", 0, None, None)?;
    }
    Ok::<(), CoreError>(())
}

pub fn cast_pause() -> Result<(), CoreError> {
    let protocol = with_session(|s| s.protocol.clone())?;
    if protocol == "dlna" {
        let url = target_control_url()?;
        soap_action(&url, "Pause", &[])?;
    } else {
        wrz_request("pause", 0, None, None)?;
    }
    Ok::<(), CoreError>(())
}

pub fn cast_seek(position_ms: i64) -> Result<(), CoreError> {
    let protocol = with_session(|s| s.protocol.clone())?;
    if protocol == "dlna" {
        let url = target_control_url()?;
        let pos = format!("{:02}:{:02}:{:02}",
            position_ms / 3_600_000,
            (position_ms / 60_000) % 60,
            (position_ms / 1000) % 60,
        );
        soap_action(&url, "Seek", &[("Unit", "REL_TIME"), ("Target", &pos)])?;
    } else {
        wrz_request("seek", position_ms, None, None)?;
    }
    Ok::<(), CoreError>(())
}

pub fn cast_stop() -> Result<(), CoreError> {
    let protocol = with_session(|s| s.protocol.clone())?;
    if protocol == "dlna" {
        let url = target_control_url()?;
        soap_action(&url, "Stop", &[])?;
    } else {
        wrz_request("stop", 0, None, None)?;
        // 关闭 TCP 连接
        with_session(|s| {
            s.wrz_writer.take();
            Ok::<(), CoreError>(())
        })?;
    }
    with_session(|s| {
        s.target = None;
        s.protocol.clear();
        s.uri.clear();
        Ok::<(), CoreError>(())
    })?;
    Ok::<(), CoreError>(())
}

fn target_control_url() -> Result<String, CoreError> {
    with_session(|s| {
        s.target.as_ref()
            .map(|t| t.control_url.clone())
            .ok_or_else(|| CoreError::Io(std::io::Error::new(
                std::io::ErrorKind::NotFound, "未选择投屏设备",
            )))
    })?
}

/// 查询播放状态。DLNA 用 GetPositionInfo；WrzCast 用 status 指令。
pub fn cast_status() -> Result<PlaybackInfo, CoreError> {
    let (protocol, control_url) = with_session(|s| {
        (
            s.protocol.clone(),
            s.target.as_ref().map(|t| t.control_url.clone()).unwrap_or_default(),
        )
    })?;

    if protocol == "dlna" {
        let response = soap_action(&control_url, "GetPositionInfo", &[])?;
        let rel = extract_tag_text(&response, "RelTime").unwrap_or_default();
        let dur = extract_tag_text(&response, "TrackDuration").unwrap_or_default();
        let position_ms = parse_hhmmss(&rel);
        let duration_ms = parse_hhmmss(&dur);
        let state = if position_ms > 0 { "PLAYING".to_string() } else { "STOPPED".to_string() };
        Ok(PlaybackInfo { position_ms, duration_ms, state })
    } else {
        let result = wrz_request("status", 0, None, None)?;
        Ok(PlaybackInfo {
            position_ms: result.position,
            duration_ms: result.duration,
            state: if result.state.is_empty() { "STOPPED".into() } else { result.state },
        })
    }
}

fn parse_hhmmss(s: &str) -> i64 {
    let parts: Vec<&str> = s.split(':').collect();
    if parts.len() != 3 {
        return 0;
    }
    let h: i64 = parts[0].parse().unwrap_or(0);
    let m: i64 = parts[1].parse().unwrap_or(0);
    let sec: f64 = parts[2].parse().unwrap_or(0.0);
    (h * 3600 + m * 60) * 1000 + (sec * 1000.0) as i64
}

/// WrzCast 发送一条指令并返回 result 消息。复用 TCP 连接。
fn wrz_request(
    msg_type: &str,
    position: i64,
    uri: Option<&str>,
    title: Option<&str>,
) -> Result<WrzMessage, CoreError> {
    let target = with_session(|s| {
        s.target.clone().ok_or_else(|| {
            CoreError::Io(std::io::Error::new(std::io::ErrorKind::NotFound, "未选择投屏设备"))
        })
    })??;

    // 若已连接且目标一致则复用，否则新建连接
    let need_connect = with_session(|s| {
        match s.wrz_writer.as_ref() {
            None => true,
            Some(_) => s.target.as_ref()
                .map(|t| t.host != target.host || t.port != target.port)
                .unwrap_or(true),
        }
    })?;

    if need_connect {
        with_session(|s| { s.wrz_writer.take(); Ok::<(), CoreError>(()) })?;
        let addr = SocketAddr::new(
            target.host.parse().map_err(|_| {
                CoreError::Io(std::io::Error::new(std::io::ErrorKind::InvalidInput, "无效主机"))
            })?,
            target.port,
        );
        let stream = TcpStream::connect_timeout(&addr, Duration::from_millis(3000))?;
        stream.set_read_timeout(Some(Duration::from_millis(5000)))?;
        with_session(|s| { s.wrz_writer = Some(stream); Ok::<(), CoreError>(()) })?;
    }

    let request_id: String = with_session(|s| {
        // 用时间戳作为 requestId（每次唯一）
        Ok::<_, CoreError>(format!("{}", std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_nanos()))
    })??;

    let mut msg = WrzMessage {
        msg_type: msg_type.to_string(),
        protocol: WRZ_PROTOCOL.into(),
        version: WRZ_VERSION,
        request_id: request_id.clone(),
        position,
        ..Default::default()
    };
    if let Some(u) = uri { msg.uri = u.to_string(); }
    if let Some(t) = title { msg.title = t.to_string(); }
    let line = serde_json::to_string(&wrz_to_json_value(&msg))?;

    // 写入与读取（借用 writer 的局部作用域，避免锁跨 IO）
    let response_line = {
        let mut guard = SESSION.lock().map_err(|_| {
            CoreError::Io(std::io::Error::other("投屏会话锁被污染"))
        })?;
        let session = guard.as_mut().unwrap();
        let writer = session.wrz_writer.as_mut().ok_or_else(|| {
            CoreError::Io(std::io::Error::new(std::io::ErrorKind::NotConnected, "TCP 未连接"))
        })?;
        writer.write_all(line.as_bytes())?;
        writer.write_all(b"\n")?;
        writer.flush()?;

        let mut reader = BufReader::new(writer.try_clone()?);
        loop {
            let mut response = String::new();
            let n = reader.read_line(&mut response)?;
            if n == 0 {
                return Err(CoreError::Io(std::io::Error::new(
                    std::io::ErrorKind::ConnectionAborted, "接收端断开连接",
                )));
            }
            let value: serde_json::Value = match serde_json::from_str(response.trim()) {
                Ok(v) => v,
                Err(_) => continue,
            };
            let result = json_to_wrz(&value);
            if result.msg_type == "result" && result.request_id == request_id {
                break result;
            }
        }
    };
    if !response_line.success {
        return Err(CoreError::Io(std::io::Error::new(
            std::io::ErrorKind::Other,
            if response_line.message.is_empty() { "接收端返回失败".to_string() } else { response_line.message },
        )));
    }
    Ok(response_line)
}

// ─────────────────────────────────────────────────────────────
// WrzCast 接收端
// ─────────────────────────────────────────────────────────────

/// 启动 WrzCast 接收端：UDP 47890 响应 discover + TCP 47891 接收指令。
/// 返回实际监听的 TCP 端口。
pub fn wrz_start_receiver(name: &str) -> Result<u16, CoreError> {
    let ip = local_ip()?;
    let _ = ip;

    // 绑定 TCP 控制端口（占用时递增，最多 20 次）
    let (listener, port) = {
        let mut last = None;
        let mut bound = None;
        for i in 0..20 {
            let p = WRZ_CONTROL_PORT + i;
            match TcpListener::bind(SocketAddr::from(([0, 0, 0, 0], p))) {
                Ok(l) => { bound = Some((l, p)); break; }
                Err(e) => last = Some(e),
            }
        }
        bound.ok_or_else(|| CoreError::Io(last.unwrap()))?
    };
    let _ = listener.set_nonblocking(true);

    // UDP 发现端口（SO_REUSEADDR 通过 std 无法直接设置，绑定失败时降级为仅 TCP）
    let discovery = UdpSocket::bind(SocketAddr::from(([0, 0, 0, 0], WRZ_DISCOVERY_PORT))).ok();
    if let Some(ref sock) = discovery {
        let _ = sock.set_read_timeout(Some(Duration::from_millis(300)));
    }

    with_session(|s| {
        s.receiver_name = name.to_string();
        s.receiver_state = "STOPPED".into();
        s.receiver_stop.store(false, Ordering::Relaxed);
        Ok::<(), CoreError>(())
    })?;

    let stop_tcp = with_session(|s| Arc::clone(&s.receiver_stop))?;
    let stop_udp = Arc::clone(&stop_tcp);

    // TCP accept 线程
    let tcp_thread = std::thread::spawn(move || {
        while !stop_tcp.load(Ordering::Relaxed) {
            match listener.accept() {
                Ok((stream, _)) => {
                    if let Err(e) = handle_receiver_client(stream) {
                        let _ = e;
                    }
                }
                Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    std::thread::sleep(Duration::from_millis(80));
                }
                Err(_) => break,
            }
        }
    });

    // UDP discover 响应线程
    let mut threads = vec![tcp_thread];
    if let Some(sock) = discovery {
        let t = std::thread::spawn(move || {
            let mut buf = [0u8; 2048];
            while !stop_udp.load(Ordering::Relaxed) {
                let (n, from) = match sock.recv_from(&mut buf) {
                    Ok(v) => v,
                    Err(_) => continue,
                };
                let value: serde_json::Value = match serde_json::from_slice(&buf[..n]) {
                    Ok(v) => v,
                    Err(_) => continue,
                };
                let msg = json_to_wrz(&value);
                if msg.msg_type != "discover" || msg.protocol != WRZ_PROTOCOL {
                    continue;
                }
                let (id, name, port) = with_session(|s| {
                    (s.receiver_id.clone(), s.receiver_name.clone(), port)
                }).unwrap_or((String::new(), String::new(), 0));
                let announce = WrzMessage {
                    msg_type: "announce".into(),
                    protocol: WRZ_PROTOCOL.into(),
                    version: WRZ_VERSION,
                    id,
                    name,
                    port,
                    ..Default::default()
                };
                if let Ok(bytes) = serde_json::to_vec(&wrz_to_json_value(&announce)) {
                    let _ = sock.send_to(&bytes, from);
                }
            }
        });
        threads.push(t);
    }

    with_session(|s| { s.receiver_threads = threads; Ok::<(), CoreError>(()) })?;
    Ok(port)
}

/// 处理接收端的一个 TCP 客户端连接。
fn handle_receiver_client(stream: TcpStream) -> Result<(), CoreError> {
    let mut reader = BufReader::new(stream.try_clone()?);
    let mut writer = stream;
    loop {
        let mut line = String::new();
        let n = reader.read_line(&mut line)?;
        if n == 0 { break; }
        let value: serde_json::Value = match serde_json::from_str(line.trim()) {
            Ok(v) => v,
            Err(_) => continue,
        };
        let req = json_to_wrz(&value);
        let result = handle_receiver_request(&req);
        let response = serde_json::to_string(&wrz_to_json_value(&result))?;
        writer.write_all(response.as_bytes())?;
        writer.write_all(b"\n")?;
        writer.flush()?;
    }
    Ok::<(), CoreError>(())
}

fn handle_receiver_request(req: &WrzMessage) -> WrzMessage {
    let mut result = WrzMessage {
        msg_type: "result".into(),
        request_id: req.request_id.clone(),
        success: true,
        ..Default::default()
    };
    match req.msg_type.as_str() {
        "load" => {
            with_session(|s| {
                s.receiver_uri = req.uri.clone();
                s.receiver_state = "TRANSITIONING".into();
                s.receiver_position_ms = req.position.max(0);
                s.receiver_duration_ms = 0;
                Ok::<(), CoreError>(())
            }).ok();
        }
        "play" => { with_session(|s| { s.receiver_state = "PLAYING".into(); Ok::<(), CoreError>(()) }).ok(); }
        "pause" => { with_session(|s| { s.receiver_state = "PAUSED_PLAYBACK".into(); Ok::<(), CoreError>(()) }).ok(); }
        "seek" => { with_session(|s| { s.receiver_position_ms = req.position.max(0); Ok::<(), CoreError>(()) }).ok(); }
        "stop" => {
            with_session(|s| {
                s.receiver_state = "STOPPED".into();
                s.receiver_uri.clear();
                Ok::<(), CoreError>(())
            }).ok();
        }
        "status" => {
            let (pos, dur, state) = with_session(|s| {
                (s.receiver_position_ms, s.receiver_duration_ms, s.receiver_state.clone())
            }).unwrap_or((0, 0, "STOPPED".into()));
            result.position = pos;
            result.duration = dur;
            result.state = state;
        }
        _ => {
            result.success = false;
            result.message = "不支持的消息类型".into();
        }
    }
    result
}

/// 停止 WrzCast 接收端。
pub fn wrz_stop_receiver() -> Result<(), CoreError> {
    // 先把线程取出来再释放会话锁：接收线程处理指令时也会拿同一把锁，
    // 持锁 join 会造成死锁。
    let threads = with_session(|s| {
        s.receiver_stop.store(true, Ordering::Relaxed);
        std::mem::take(&mut s.receiver_threads)
    })?;
    for t in threads {
        let _ = t.join();
    }
    with_session(|s| {
        s.receiver_state = "STOPPED".into();
        s.receiver_uri.clear();
        Ok::<(), CoreError>(())
    })?
}

/// 查询接收端当前状态与媒体信息。
pub fn receiver_info() -> Result<serde_json::Value, CoreError> {
    use serde_json::json;
    with_session(|s| {
        Ok(json!({
            "running": !s.receiver_threads.is_empty(),
            "name": s.receiver_name,
            "id": s.receiver_id,
            "state": s.receiver_state,
            "uri": s.receiver_uri,
            "position_ms": s.receiver_position_ms,
            "duration_ms": s.receiver_duration_ms,
            "dlna_port": s.dlna_port,
            "dlna_location": s.dlna_location,
            "protocols": if s.dlna_port > 0 { "wrzcast,dlna" } else { "wrzcast" },
        }))
    })?
}

/// 接收端本地停止当前媒体：清空媒体 URI，但保留接收端服务继续可被发现。
pub fn receiver_stop_media() -> Result<(), CoreError> {
    with_session(|s| {
        s.receiver_uri.clear();
        s.receiver_position_ms = 0;
        s.receiver_duration_ms = 0;
        s.receiver_state = "STOPPED".into();
        Ok::<(), CoreError>(())
    })?
}

/// 接收端播放进度更新（由 Dart 播放器定期同步）。
pub fn receiver_update_progress(position_ms: i64, duration_ms: i64, playing: bool) -> Result<(), CoreError> {
    with_session(|s| {
        s.receiver_position_ms = position_ms;
        s.receiver_duration_ms = duration_ms;
        s.receiver_state = if playing { "PLAYING".into() } else { "PAUSED_PLAYBACK".into() };
        Ok::<(), CoreError>(())
    })?
}

// ─────────────────────────────────────────────────────────────
// 本地视频流服务（Range 支持）
// ─────────────────────────────────────────────────────────────

struct StreamServer {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
    port: u16,
}

static STREAM_SERVER: Mutex<Option<StreamServer>> = Mutex::new(None);

/// 启动本地视频 HTTP 流服务。port=0 表示自动分配。
pub fn start_stream_server(port: u16, file_path: &str) -> Result<u16, CoreError> {
    let listener = TcpListener::bind(SocketAddr::from(([0, 0, 0, 0], port)))?;
    let actual_port = listener.local_addr()?.port();
    listener.set_nonblocking(true)?;
    let stop = Arc::new(AtomicBool::new(false));
    let stop_flag = Arc::clone(&stop);
    let path = file_path.to_string();

    let thread = std::thread::spawn(move || {
        while !stop_flag.load(Ordering::Relaxed) {
            match listener.accept() {
                Ok((mut stream, _)) => {
                    let p = path.clone();
                    if let Err(e) = serve_video(&mut stream, &p) {
                        let _ = e;
                    }
                }
                Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    std::thread::sleep(Duration::from_millis(50));
                }
                Err(_) => break,
            }
        }
    });
    if let Ok(mut guard) = STREAM_SERVER.lock() {
        if let Some(old) = guard.take() {
            old.stop.store(true, Ordering::Relaxed);
            if let Some(t) = old.thread { let _ = t.join(); }
        }
        *guard = Some(StreamServer { stop, thread: Some(thread), port: actual_port });
    }
    Ok(actual_port)
}

pub fn stop_stream_server() -> Result<(), CoreError> {
    if let Ok(mut guard) = STREAM_SERVER.lock() {
        if let Some(old) = guard.take() {
            old.stop.store(true, Ordering::Relaxed);
            if let Some(t) = old.thread { let _ = t.join(); }
        }
    }
    Ok::<(), CoreError>(())
}

pub fn stream_server_port() -> Result<u16, CoreError> {
    STREAM_SERVER.lock()
        .ok()
        .and_then(|g| g.as_ref().map(|s| s.port))
        .ok_or_else(|| CoreError::Io(std::io::Error::new(
            std::io::ErrorKind::NotFound, "流服务未启动",
        )))
}

fn serve_video(stream: &mut TcpStream, file_path: &str) -> Result<(), CoreError> {
    use std::io::Read;
    let mut buf = [0u8; 4096];
    let n = stream.read(&mut buf)?;
    let request = String::from_utf8_lossy(&buf[..n]);
    if !request.starts_with("GET") {
        return Ok(());
    }
    let file = std::fs::File::open(file_path)?;
    let size = file.metadata()?.len();
    let mime = mime_of(file_path);
    let range = request.lines()
        .find(|l| l.to_ascii_lowercase().starts_with("range:"))
        .and_then(|l| l.split_once(':'))
        .map(|(_, v)| v.trim().to_string());

    let (status, start, end) = match range {
        None => ("200 OK", 0u64, size.saturating_sub(1)),
        Some(r) => {
            let value = r.strip_prefix("bytes=").unwrap_or(&r);
            let mut parts = value.splitn(2, '-');
            let s: u64 = parts.next().unwrap_or("").parse().unwrap_or(0);
            let e: u64 = parts.next().unwrap_or("")
                .parse()
                .unwrap_or(size.saturating_sub(1))
                .min(size.saturating_sub(1));
            if s >= size || s > e {
                let resp = format!(
                    "HTTP/1.1 416 Requested Range Not Satisfiable\r\nContent-Range: bytes */{size}\r\nContent-Length: 0\r\n\r\n"
                );
                stream.write_all(resp.as_bytes())?;
                return Ok(());
            }
            ("206 Partial Content", s, e)
        }
    };
    let length = end - start + 1;
    let header = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {mime}\r\nContent-Length: {length}\r\n\
         Accept-Ranges: bytes\r\nContent-Range: bytes {start}-{end}/{size}\r\n\
         Connection: close\r\n\r\n"
    );
    stream.write_all(header.as_bytes())?;

    let mut file = file;
    file.seek(std::io::SeekFrom::Start(start))?;
    let mut remaining = length;
    let mut chunk = [0u8; 64 * 1024];
    while remaining > 0 {
        let to_read = (remaining as usize).min(chunk.len());
        let n = file.read(&mut chunk[..to_read])?;
        if n == 0 { break; }
        stream.write_all(&chunk[..n])?;
        remaining -= n as u64;
    }
    stream.flush()?;
    Ok::<(), CoreError>(())
}

fn mime_of(path: &str) -> &'static str {
    let lower = path.to_ascii_lowercase();
    if lower.ends_with(".mp4") { "video/mp4" }
    else if lower.ends_with(".mkv") { "video/x-matroska" }
    else if lower.ends_with(".avi") { "video/x-msvideo" }
    else if lower.ends_with(".mov") { "video/quicktime" }
    else if lower.ends_with(".webm") { "video/webm" }
    else if lower.ends_with(".flv") { "video/x-flv" }
    else if lower.ends_with(".ts") { "video/mp2t" }
    else { "application/octet-stream" }
}

// ─────────────────────────────────────────────────────────────
// 设备列表与扫描控制
// ─────────────────────────────────────────────────────────────

/// 启动后台扫描（DLNA + WrzCast），设备列表存全局状态。
pub fn start_discovery() -> Result<(), CoreError> {
    with_session(|s| {
        s.scan_stop.store(false, Ordering::Relaxed);
        if s.scan_thread.is_some() { return Ok(()); }
        let stop = Arc::clone(&s.scan_stop);
        let thread = std::thread::spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                let mut found = Vec::new();
                if let Ok(mut dlna) = dlna_discover(1500) { found.append(&mut dlna); }
                if let Ok(mut wrz) = wrz_discover(1500) { found.append(&mut wrz); }
                if let Ok(mut guard) = SESSION.lock() {
                    if let Some(s) = guard.as_mut() {
                        // 合并：保留已有设备的稳定信息，更新列表
                        s.devices = found;
                    }
                }
                std::thread::sleep(Duration::from_millis(1500));
            }
        });
        s.scan_thread = Some(thread);
        Ok::<(), CoreError>(())
    })?
}

pub fn stop_discovery() -> Result<(), CoreError> {
    with_session(|s| {
        s.scan_stop.store(true, Ordering::Relaxed);
        if let Some(t) = s.scan_thread.take() {
            let _ = t.join();
        }
        s.devices.clear();
        Ok::<(), CoreError>(())
    })?
}

pub fn devices() -> Result<Vec<CastDevice>, CoreError> {
    with_session(|s| Ok(s.devices.clone()))?
}

pub fn set_receiver_name(name: &str) -> Result<(), CoreError> {
    with_session(|s| { s.receiver_name = name.to_string(); Ok::<(), CoreError>(()) })?
}

// ─────────────────────────────────────────────────────────────
// DLNA MediaRenderer 接收端
// ─────────────────────────────────────────────────────────────

/// DLNA 接收端的后台线程与身份信息。协议状态仍复用 CastSession 的
/// receiver_* 字段，因此 Dart 接收播放器无需区分 WrzCast / DLNA。
struct DlnaReceiver {
    stop: Arc<AtomicBool>,
    threads: Vec<JoinHandle<()>>,
    port: u16,
    udn: String,
}

static DLNA_RECEIVER: Mutex<Option<DlnaReceiver>> = Mutex::new(None);

/// 只做 ASCII 小写化，保证字节位置与原文一致（用于按索引切片）。
fn ascii_lower(s: &str) -> String {
    s.chars()
        .map(|c| if c.is_ascii_uppercase() { c.to_ascii_lowercase() } else { c })
        .collect()
}

fn xml_unescape(s: &str) -> String {
    s.replace("&apos;", "'")
        .replace("&quot;", "\"")
        .replace("&gt;", ">")
        .replace("&lt;", "<")
        .replace("&amp;", "&")
}

/// 从 SOAP body 中取出 <name>value</name>（大小写不敏感）。
fn soap_arg(body: &str, name: &str) -> Option<String> {
    let lower = ascii_lower(body);
    let open = ascii_lower(&format!("<{name}>"));
    let start = lower.find(&open)? + open.len();
    let close = ascii_lower(&format!("</{name}>"));
    let end = lower[start..].find(&close)? + start;
    Some(xml_unescape(body[start..end].trim()))
}

fn format_hhmmss(ms: i64) -> String {
    let total = ms.max(0) / 1000;
    format!("{:02}:{:02}:{:02}", total / 3600, (total / 60) % 60, total % 60)
}

fn dlna_location(ip: &str, port: u16) -> String {
    format!("http://{ip}:{port}/description.xml")
}

fn dlna_description(udn: &str, name: &str, ip: &str, port: u16) -> String {
    let uuid = format!("uuid:{udn}");
    let base = format!("http://{ip}:{port}");
    format!(
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\r\n\
         <root xmlns=\"urn:schemas-upnp-org:device-1-0\">\
         <specVersion><major>1</major><minor>0</minor></specVersion>\
         <URLBase>{base}</URLBase>\
         <device>\
         <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>\
         <friendlyName>{}</friendlyName>\
         <manufacturer>妙妙小工具</manufacturer>\
         <modelName>WrzCast Receiver</modelName>\
         <modelVersion>1</modelVersion>\
         <UDN>{uuid}</UDN>\
         <serviceList><service>\
         <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>\
         <serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>\
         <SCPDURL>/avtransport.xml</SCPDURL>\
         <controlURL>/avtransport/control</controlURL>\
         <eventSubURL>/avtransport/event</eventSubURL>\
         </service></serviceList>\
         </device></root>",
        xml_escape(name)
    )
}

fn dlna_scpd() -> String {
    let actions = [
        ("SetAVTransportURI", "in", "CurrentURI", "AVTransportURI", true),
        ("Play", "in", "Speed", "A_ARG_TYPE_Speed", false),
        ("Pause", "in", "Speed", "A_ARG_TYPE_Speed", false),
        ("Stop", "", "", "", false),
        ("Seek", "in", "Target", "A_ARG_TYPE_SeekTarget", false),
        ("GetPositionInfo", "", "", "", false),
        ("GetMediaInfo", "", "", "", false),
        ("GetTransportInfo", "", "", "", false),
        ("GetTransportSettings", "", "", "", false),
        ("GetDeviceCapabilities", "", "", "", false),
        ("GetCurrentTransportActions", "", "", "", false),
        ("SetPlayMode", "in", "NewPlayMode", "A_ARG_TYPE_PlayMode", false),
    ];
    let mut action_xml = String::new();
    for (name, direction, arg, var, extra) in actions {
        action_xml.push_str(&format!("<action><name>{name}</name>"));
        if !arg.is_empty() {
            action_xml.push_str(&format!(
                "<argumentList><argument><name>InstanceID</name><direction>in</direction>\
                 <relatedStateVariable>A_ARG_TYPE_InstanceID</relatedStateVariable></argument>\
                 <argument><name>{arg}</name><direction>{direction}</direction>\
                 <relatedStateVariable>{var}</relatedStateVariable></argument>"
            ));
            if extra {
                action_xml.push_str(
                    "<argument><name>CurrentURIMetaData</name><direction>in</direction>\
                     <relatedStateVariable>AVTransportURIMetaData</relatedStateVariable></argument>",
                );
            }
            action_xml.push_str("</argumentList>");
        }
        action_xml.push_str("</action>");
    }
    format!(
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\r\n\
         <scpd xmlns=\"urn:schemas-upnp-org:service-1-0\">\
         <specVersion><major>1</major><minor>0</minor></specVersion>\
         <actionList>{action_xml}</actionList>\
         <serviceStateTable>\
         <stateVariable sendEvents=\"yes\"><name>AVTransportURI</name><dataType>string</dataType></stateVariable>\
         <stateVariable sendEvents=\"yes\"><name>AVTransportURIMetaData</name><dataType>string</dataType></stateVariable>\
         <stateVariable sendEvents=\"yes\"><name>TransportState</name><dataType>string</dataType></stateVariable>\
         <stateVariable sendEvents=\"no\"><name>A_ARG_TYPE_InstanceID</name><dataType>uint4</dataType></stateVariable>\
         <stateVariable sendEvents=\"no\"><name>A_ARG_TYPE_Speed</name><dataType>string</dataType></stateVariable>\
         <stateVariable sendEvents=\"no\"><name>A_ARG_TYPE_SeekTarget</name><dataType>string</dataType></stateVariable>\
         <stateVariable sendEvents=\"no\"><name>A_ARG_TYPE_PlayMode</name><dataType>string</dataType></stateVariable>\
         </serviceStateTable></scpd>"
    )
}

fn dlna_soap(action: &str, body: &str) -> String {
    let (uri, pos, dur, state) = with_session(|s| {
        (
            s.receiver_uri.clone(),
            s.receiver_position_ms,
            s.receiver_duration_ms,
            s.receiver_state.clone(),
        )
    })
    .unwrap_or((String::new(), 0, 0, "STOPPED".to_string()));

    let inner = match action {
        "SetAVTransportURI" => {
            if let Some(uri) = soap_arg(body, "CurrentURI") {
                with_session(|s| {
                    s.receiver_uri = uri;
                    s.receiver_state = "STOPPED".into();
                    s.receiver_position_ms = 0;
                    s.receiver_duration_ms = 0;
                    Ok::<(), CoreError>(())
                })
                .ok();
            }
            String::new()
        }
        "SetNextAVTransportURI" | "SetPlayMode" => String::new(),
        "Play" => {
            with_session(|s| { s.receiver_state = "PLAYING".into(); Ok::<(), CoreError>(()) }).ok();
            String::new()
        }
        "Pause" => {
            with_session(|s| { s.receiver_state = "PAUSED_PLAYBACK".into(); Ok::<(), CoreError>(()) }).ok();
            String::new()
        }
        "Stop" => {
            // 保留 URI，Dart 端据此判断“仍有媒体的停止态”，不要退出播放页。
            with_session(|s| {
                s.receiver_state = "STOPPED".into();
                s.receiver_position_ms = 0;
                Ok::<(), CoreError>(())
            })
            .ok();
            String::new()
        }
        "Seek" => {
            let target = soap_arg(body, "Target").unwrap_or_default();
            let ms = parse_hhmmss(&target);
            with_session(|s| { s.receiver_position_ms = ms; Ok::<(), CoreError>(()) }).ok();
            String::new()
        }
        "GetPositionInfo" => format!(
            "<Track>1</Track><TrackDuration>{}</TrackDuration>\
             <TrackMetaData>{}</TrackMetaData><TrackURI>{}</TrackURI>\
             <RelTime>{}</RelTime><AbsTime>{}</AbsTime>\
             <FrameRate>0</FrameRate><Duration>0</Duration>",
            format_hhmmss(dur),
            xml_escape(""),
            xml_escape(&uri),
            format_hhmmss(pos),
            format_hhmmss(pos),
        ),
        "GetMediaInfo" => format!(
            "<NrTracks>1</NrTracks><MediaDuration>{}</MediaDuration>\
             <CurrentURI>{}</CurrentURI><CurrentURIMetaData></CurrentURIMetaData>\
             <NextURI></NextURI><NextURIMetaData></NextURIMetaData>\
             <PlayMedium>NETWORK</PlayMedium><RecordMedium>NOT_IMPLEMENTED</RecordMedium>\
             <WriteStatus>NOT_IMPLEMENTED</WriteStatus>",
            format_hhmmss(dur),
            xml_escape(&uri),
        ),
        "GetTransportInfo" => format!(
            "<CurrentTransportState>{}</CurrentTransportState>\
             <CurrentTransportStatus>OK</CurrentTransportStatus><CurrentSpeed>1</CurrentSpeed>",
            xml_escape(&state)
        ),
        "GetTransportSettings" => "<PlayMode>NORMAL</PlayMode>".to_string(),
        "GetDeviceCapabilities" => {
            "<PlayMedia>1</PlayMedia><RecMedia>0</RecMedia><QualityModes>0</QualityModes>".to_string()
        }
        "GetCurrentTransportActions" => {
            "<Actions>Play,Pause,Stop,Seek</Actions>".to_string()
        }
        "Next" | "Previous" => String::new(),
        _ => String::new(),
    };

    let response_tag = format!("{action}Response");
    format!(
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\r\n\
         <s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" \
         s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">\
         <s:Body><u:{response_tag} xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\">\
         {inner}</u:{response_tag}></s:Body></s:Envelope>"
    )
}

fn dlna_http_response(status: &str, content_type: &str, body: &str, extra: &str) -> Vec<u8> {
    let head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\n\
         SERVER: WrzCast/1.0 UPnP/1.0\r\n{extra}Connection: close\r\n\r\n",
        body.len()
    );
    let mut out = head.into_bytes();
    out.extend_from_slice(body.as_bytes());
    out
}

fn dlna_handle_http(
    stream: &mut TcpStream,
    ip: &str,
    port: u16,
    udn: &str,
    name: &str,
) -> Result<(), CoreError> {
    stream.set_read_timeout(Some(Duration::from_secs(3)))?;
    stream.set_write_timeout(Some(Duration::from_secs(3)))?;
    let mut reader = BufReader::new(stream.try_clone()?);

    let mut request_line = String::new();
    if reader.read_line(&mut request_line)? == 0 {
        return Ok(());
    }
    let mut headers: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line)? == 0 || line == "\r\n" || line == "\n" {
            break;
        }
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(ascii_lower(k.trim()), v.trim().to_string());
        }
    }
    let content_length: usize = headers
        .get("content-length")
        .and_then(|v| v.parse().ok())
        .unwrap_or(0)
        .min(1024 * 1024);
    let mut body = vec![0u8; content_length];
    if content_length > 0 {
        reader.read_exact(&mut body)?;
    }
    let body_str = String::from_utf8_lossy(&body);

    let pieces: Vec<&str> = request_line.split_whitespace().collect();
    let method = pieces.first().copied().unwrap_or("");
    let path = pieces.get(1).copied().unwrap_or("/").split('?').next().unwrap_or("/");

    let response = match (method, path) {
        ("GET", "/" | "/description.xml") => dlna_http_response(
            "200 OK",
            "text/xml; charset=\"utf-8\"",
            &dlna_description(udn, name, ip, port),
            "",
        ),
        ("GET", "/avtransport.xml") => dlna_http_response(
            "200 OK",
            "text/xml; charset=\"utf-8\"",
            &dlna_scpd(),
            "",
        ),
        ("POST", "/avtransport/control") => {
            let soap_action = headers
                .get("soapaction")
                .map(|v| v.trim_matches('"').to_string())
                .unwrap_or_default();
            let action = soap_action.rsplit('#').next().unwrap_or("").to_string();
            let action = if action.is_empty() {
                soap_arg(&body_str, "u.SetAVTransportURI")
                    .map(|_| "SetAVTransportURI".to_string())
                    .unwrap_or_default()
            } else {
                action
            };
            dlna_http_response(
                "200 OK",
                "text/xml; charset=\"utf-8\"",
                &dlna_soap(&action, &body_str),
                "EXT:\r\n",
            )
        }
        ("SUBSCRIBE", "/avtransport/event" | "/avtransport.xml") => {
            let sid = format!("uuid:{}", uuid_like());
            dlna_http_response(
                "200 OK",
                "text/xml; charset=\"utf-8\"",
                "",
                &format!("SID: {sid}\r\nTIMEOUT: Second-1800\r\n"),
            )
        }
        ("UNSUBSCRIBE", _) => dlna_http_response("200 OK", "text/plain", "", ""),
        ("NOTIFY", _) => dlna_http_response("200 OK", "text/plain", "", ""),
        _ => dlna_http_response("404 Not Found", "text/plain", "Not Found", ""),
    };
    stream.write_all(&response)?;
    stream.flush()?;
    Ok(())
}

/// 绑定 239.255.255.250:1900 并加入组播组，用于响应 M-SEARCH。
fn dlna_ssdp_socket() -> Result<UdpSocket, CoreError> {
    use socket2::{Domain, Protocol, Socket, Type};
    let socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
    socket.set_reuse_address(true)?;
    // Android 多网卡时必须按具体接口加入组播；用 UNSPECIFIED 在某些机型上
    // 只能收到回环包，收不到局域网控制点的 M-SEARCH。
    let iface = match local_ip()? {
        IpAddr::V4(v4) => v4,
        IpAddr::V6(_) => std::net::Ipv4Addr::UNSPECIFIED,
    };
    let addr: socket2::SockAddr = SocketAddr::from(([0u8, 0, 0, 0], 1900)).into();
    socket.bind(&addr)?;
    socket.join_multicast_v4(&std::net::Ipv4Addr::new(239, 255, 255, 250), &iface)?;
    let udp: UdpSocket = socket.into();
    udp.set_read_timeout(Some(Duration::from_millis(300)))?;
    Ok(udp)
}

fn dlna_send_notify(ip: &str, port: u16, udn: &str, sock: &UdpSocket) {
    let location = dlna_location(ip, port);
    let target = SocketAddr::from((std::net::Ipv4Addr::new(239, 255, 255, 250), 1900));
    let uuid = format!("uuid:{udn}");
    let entries = [
        ("upnp:rootdevice".to_string(), format!("{uuid}::upnp:rootdevice")),
        (uuid.clone(), uuid.clone()),
        (
            "urn:schemas-upnp-org:device:MediaRenderer:1".to_string(),
            format!("{uuid}::urn:schemas-upnp-org:device:MediaRenderer:1"),
        ),
        (
            "urn:schemas-upnp-org:service:AVTransport:1".to_string(),
            format!("{uuid}::urn:schemas-upnp-org:service:AVTransport:1"),
        ),
    ];
    for (nt, usn) in entries {
        let msg = format!(
            "NOTIFY * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\n\
             CACHE-CONTROL: max-age=1800\r\nLOCATION: {location}\r\nNT: {nt}\r\n\
             NTS: ssdp:alive\r\nSERVER: WrzCast/1.0 UPnP/1.0\r\nUSN: {usn}\r\n\r\n"
        );
        let _ = sock.send_to(msg.as_bytes(), target);
    }
}

/// 启动 DLNA MediaRenderer。返回实际监听端口。
pub fn dlna_start_receiver(name: &str, preferred_port: u16) -> Result<u16, CoreError> {
    let ip = local_ip()?.to_string();
    let (listener, port) = {
        let mut last = None;
        let mut bound = None;
        let start = if preferred_port == 0 { 8088 } else { preferred_port };
        for i in 0..20 {
            let p = start + i;
            match TcpListener::bind(SocketAddr::from(([0u8, 0, 0, 0], p))) {
                Ok(l) => { bound = Some((l, p)); break; }
                Err(e) => last = Some(e),
            }
        }
        bound.ok_or_else(|| {
            CoreError::Io(last.unwrap_or_else(|| std::io::Error::other("无可用 DLNA 端口")))
        })?
    };
    listener.set_nonblocking(true)?;
    dlna_stop_receiver()?;

    let udn = with_session(|s| s.dlna_udn.clone())?;
    let stop = Arc::new(AtomicBool::new(false));
    let mut threads = Vec::new();

    let http_stop = Arc::clone(&stop);
    let http_ip = ip.clone();
    let http_udn = udn.clone();
    let http_name = name.to_string();
    threads.push(std::thread::spawn(move || {
        while !http_stop.load(Ordering::Relaxed) {
            match listener.accept() {
                Ok((mut stream, _)) => {
                    if let Err(e) = dlna_handle_http(&mut stream, &http_ip, port, &http_udn, &http_name) {
                        let _ = e;
                    }
                }
                Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    std::thread::sleep(Duration::from_millis(40));
                }
                Err(_) => break,
            }
        }
    }));

    let ssdp_stop = Arc::clone(&stop);
    let ssdp_ip = ip.clone();
    let ssdp_udn = udn.clone();
    threads.push(std::thread::spawn(move || {
        let sock = match dlna_ssdp_socket() {
            Ok(s) => s,
            Err(_) => return, // 1900 被占用时退化为仅 NOTIFY 宣告
        };
        let mut buf = [0u8; 4096];
        while !ssdp_stop.load(Ordering::Relaxed) {
            let (n, from) = match sock.recv_from(&mut buf) {
                Ok(v) => v,
                Err(_) => continue,
            };
            let text = String::from_utf8_lossy(&buf[..n]);
            if !ascii_lower(&text).starts_with("m-search") {
                continue;
            }
            let st = text
                .lines()
                .find(|l| ascii_lower(l).starts_with("st:"))
                .and_then(|l| l.split_once(':'))
                .map(|(_, v)| v.trim().to_string())
                .unwrap_or_default();
            let stl = ascii_lower(&st);
            let uuid = format!("uuid:{ssdp_udn}");
            let pairs: Vec<(String, String)> = if stl == "ssdp:all" || stl.is_empty() {
                vec![
                    ("upnp:rootdevice".into(), format!("{uuid}::upnp:rootdevice")),
                    (uuid.clone(), uuid.clone()),
                    (
                        "urn:schemas-upnp-org:device:MediaRenderer:1".into(),
                        format!("{uuid}::urn:schemas-upnp-org:device:MediaRenderer:1"),
                    ),
                    (
                        "urn:schemas-upnp-org:service:AVTransport:1".into(),
                        format!("{uuid}::urn:schemas-upnp-org:service:AVTransport:1"),
                    ),
                ]
            } else if stl == "upnp:rootdevice" {
                vec![("upnp:rootdevice".into(), format!("{uuid}::upnp:rootdevice"))]
            } else if stl == "urn:schemas-upnp-org:device:mediarenderer:1" {
                vec![(
                    "urn:schemas-upnp-org:device:MediaRenderer:1".into(),
                    format!("{uuid}::urn:schemas-upnp-org:device:MediaRenderer:1"),
                )]
            } else if stl == "urn:schemas-upnp-org:service:avtransport:1" {
                vec![(
                    "urn:schemas-upnp-org:service:AVTransport:1".into(),
                    format!("{uuid}::urn:schemas-upnp-org:service:AVTransport:1"),
                )]
            } else if stl == uuid {
                vec![(uuid.clone(), uuid.clone())]
            } else {
                Vec::new()
            };
            let location = dlna_location(&ssdp_ip, port);
            for (st, usn) in pairs {
                let msg = format!(
                    "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nEXT:\r\n\
                     LOCATION: {location}\r\nSERVER: WrzCast/1.0 UPnP/1.0\r\n\
                     ST: {st}\r\nUSN: {usn}\r\nCONTENT-LENGTH: 0\r\n\r\n"
                );
                let _ = sock.send_to(msg.as_bytes(), from);
            }
        }
    }));

    let notify_stop = Arc::clone(&stop);
    let notify_ip = ip.clone();
    let notify_udn = udn.clone();
    threads.push(std::thread::spawn(move || {
        // NOTIFY 发往组播地址，同样需要 SO_BROADCAST + 绑定出口网卡，
        // 否则 Android 上 send_to 失败，DLNA 控制点永远发现不了接收端。
        let sock = match broadcast_socket(0) {
            Ok(s) => s,
            Err(_) => return,
        };
        let mut counter = 0u32;
        while !notify_stop.load(Ordering::Relaxed) {
            if counter == 0 {
                dlna_send_notify(&notify_ip, port, &notify_udn, &sock);
            }
            counter = (counter + 1) % 30;
            std::thread::sleep(Duration::from_secs(1));
        }
    }));

    let location = dlna_location(&ip, port);
    with_session(|s| {
        s.dlna_port = port;
        s.dlna_location = location;
        Ok::<(), CoreError>(())
    })??;

    // 旧实例已在上面停止，这里直接覆盖。
    let mut guard = DLNA_RECEIVER
        .lock()
        .map_err(|_| CoreError::Io(std::io::Error::other("DLNA 接收端锁被污染")))?;
    *guard = Some(DlnaReceiver { stop, threads, port, udn });
    Ok(port)
}

pub fn dlna_stop_receiver() -> Result<(), CoreError> {
    let old = DLNA_RECEIVER
        .lock()
        .map_err(|_| CoreError::Io(std::io::Error::other("DLNA 接收端锁被污染")))?
        .take();
    if let Some(state) = old {
        state.stop.store(true, Ordering::Relaxed);
        for t in state.threads {
            let _ = t.join();
        }
    }
    with_session(|s| {
        s.dlna_port = 0;
        s.dlna_location.clear();
        Ok::<(), CoreError>(())
    })??;
    Ok(())
}

/// 同时启动 WrzCast 与 DLNA 接收端。任意一方启动成功即视为成功。
pub fn start_receivers(name: &str) -> Result<u16, CoreError> {
    let wrz = wrz_start_receiver(name);
    let dlna = dlna_start_receiver(name, 0);
    match (wrz, dlna) {
        (Ok(port), _) => Ok(port),
        (Err(_), Ok(port)) => Ok(port),
        (Err(e), Err(_)) => Err(e),
    }
}

pub fn stop_receivers() -> Result<(), CoreError> {
    let a = wrz_stop_receiver();
    let b = dlna_stop_receiver();
    a.and(b)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    // 这些用例共用全局 receiver 状态，串行化避免并行测试互相覆盖。
    static RECEIVER_STATE_LOCK: Mutex<()> = Mutex::new(());

    #[test]
    fn parse_hhmmss_basic() {
        assert_eq!(parse_hhmmss("00:01:30"), 90_000);
        assert_eq!(parse_hhmmss("01:00:00"), 3_600_000);
        assert_eq!(parse_hhmmss("invalid"), 0);
    }

    #[test]
    fn xml_escape_and_extract() {
        assert_eq!(xml_escape("a&b<c>"), "a&amp;b&lt;c&gt;");
        let xml = "<root><friendlyName>客厅电视</friendlyName></root>";
        assert_eq!(extract_tag_text(xml, "friendlyName").as_deref(), Some("客厅电视"));
    }

    #[test]
    fn wrz_json_roundtrip() {
        let m = WrzMessage {
            msg_type: "announce".into(),
            protocol: WRZ_PROTOCOL.into(),
            version: 1,
            id: "dev-1".into(),
            name: "电视".into(),
            port: 47891,
            ..Default::default()
        };
        let v = wrz_to_json_value(&m);
        assert_eq!(v["type"], "announce");
        assert_eq!(v["requestId"], serde_json::Value::Null);
        let back = json_to_wrz(&v);
        assert_eq!(back.id, "dev-1");
        assert_eq!(back.port, 47891);
    }

    #[test]
    fn receiver_request_status() {
        let _guard = RECEIVER_STATE_LOCK.lock().unwrap();
        with_session(|s| {
            s.receiver_position_ms = 1234;
            s.receiver_duration_ms = 5000;
            s.receiver_state = "PLAYING".into();
            Ok::<(), CoreError>(())
        }).unwrap();
        let req = WrzMessage { msg_type: "status".into(), ..Default::default() };
        let result = handle_receiver_request(&req);
        assert!(result.success);
        assert_eq!(result.position, 1234);
        assert_eq!(result.state, "PLAYING");
    }

    #[test]
    fn soap_arg_extracts_and_unescapes() {
        let body = "<u:SetAVTransportURI><InstanceID>0</InstanceID>\
                    <CurrentURI>http://host/a.mp4?x=1&amp;y=2</CurrentURI>\
                    </u:SetAVTransportURI>";
        assert_eq!(
            soap_arg(body, "CurrentURI").as_deref(),
            Some("http://host/a.mp4?x=1&y=2")
        );
        assert_eq!(soap_arg(body, "Missing"), None);
    }

    #[test]
    fn dlna_description_advertises_avtransport() {
        let xml = dlna_description("dev-1", "客厅 & 电视", "192.168.1.9", 8088);
        assert!(xml.contains("<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>"));
        assert!(xml.contains("<serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>"));
        assert!(xml.contains("<URLBase>http://192.168.1.9:8088</URLBase>"));
        assert!(xml.contains("客厅 &amp; 电视"));
    }

    #[test]
    fn dlna_soap_position_info_uses_receiver_state() {
        let _guard = RECEIVER_STATE_LOCK.lock().unwrap();
        with_session(|s| {
            s.receiver_uri = "http://192.168.1.2:9000/".into();
            s.receiver_position_ms = 90_000;
            s.receiver_duration_ms = 600_000;
            s.receiver_state = "PLAYING".into();
            Ok::<(), CoreError>(())
        })
        .unwrap();
        let xml = dlna_soap("GetPositionInfo", "");
        assert!(xml.contains("<RelTime>00:01:30</RelTime>"));
        assert!(xml.contains("<TrackDuration>00:10:00</TrackDuration>"));
        assert!(xml.contains("http://192.168.1.2:9000/"));

        let xml = dlna_soap("GetTransportInfo", "");
        assert!(xml.contains("<CurrentTransportState>PLAYING</CurrentTransportState>"));
    }

    #[test]
    fn dlna_set_uri_and_seek_update_receiver() {
        let _guard = RECEIVER_STATE_LOCK.lock().unwrap();
        let body = "<CurrentURI>http://host/video.mp4</CurrentURI>";
        dlna_soap("SetAVTransportURI", body);
        let info = with_session(|s| {
            Ok::<_, CoreError>((s.receiver_uri.clone(), s.receiver_state.clone()))
        })
        .unwrap()
        .unwrap();
        assert_eq!(info.0, "http://host/video.mp4");
        assert_eq!(info.1, "STOPPED");

        dlna_soap("Seek", "<Target>00:02:05</Target>");
        let pos = with_session(|s| Ok::<_, CoreError>(s.receiver_position_ms))
            .unwrap()
            .unwrap();
        assert_eq!(pos, 125_000);
        dlna_soap("Play", "");
        let state = with_session(|s| Ok::<_, CoreError>(s.receiver_state.clone()))
            .unwrap()
            .unwrap();
        assert_eq!(state, "PLAYING");
    }
}
