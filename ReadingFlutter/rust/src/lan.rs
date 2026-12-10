//! 局域网服务：本机 IP 探测 + 简易 HTTP 文件上传接收。
//! 用于「远程扫码导入」：手机开热点服务，电脑浏览器扫码后上传 zip/视频。
//! 仅用标准库 std::net，不引入额外 HTTP 框架，保持内核轻量。

use crate::error::CoreError;
use serde::Serialize;
use std::io::{Read, Write};
use std::net::{IpAddr, SocketAddr, TcpListener, UdpSocket};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;

/// 服务运行句柄。全局单例，Dart 侧通过 C ABI 启停。
static SERVER: Mutex<Option<ServerHandle>> = Mutex::new(None);

struct ServerHandle {
    port: u16,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

#[derive(Debug, Serialize)]
pub struct LanInfo {
    pub ip: String,
    pub port: u16,
}

/// 探测本机局域网 IP：UDP connect 不会真正发包，只是让内核选出出口网卡地址。
pub fn local_ip() -> Result<String, CoreError> {
    let socket = UdpSocket::bind("0.0.0.0:0")?;
    socket.connect("223.5.5.5:80")?; // 公共 DNS，仅用于选路，不发数据
    let addr = socket.local_addr()?;
    match addr.ip() {
        IpAddr::V4(v4) if !v4.is_loopback() => Ok(v4.to_string()),
        _ => Err(CoreError::Io(std::io::Error::new(
            std::io::ErrorKind::NotFound,
            "未找到局域网 IP，请确认已连接 Wi-Fi",
        ))),
    }
}

/// 获取（或创建）全局接收服务。返回 ip + port。
pub fn start_server(port: u16, save_dir: &str) -> Result<LanInfo, CoreError> {
    let ip = local_ip()?;

    // 已在运行：直接复用（在 guard 作用域内取出 port，避免借用逃出）
    if let Ok(guard) = SERVER.lock() {
        if let Some(ref handle) = *guard {
            return Ok(LanInfo { ip, port: handle.port });
        }
    }

    std::fs::create_dir_all(save_dir)?;
    let addr = SocketAddr::from(([0, 0, 0, 0], port));
    let listener = TcpListener::bind(addr)?;
    listener.set_nonblocking(true)?;

    let stop = Arc::new(AtomicBool::new(false));
    let stop_flag = Arc::clone(&stop);
    let dir = save_dir.to_string();
    let actual_port = listener.local_addr()?.port();

    let thread = std::thread::spawn(move || {
        while !stop_flag.load(Ordering::Relaxed) {
            match listener.accept() {
                Ok((mut stream, _)) => {
                    // 浏览器常会建立预连接但不发数据；若在主 accept 循环里同步处理，
                    // 一个空连接就能把整个服务阻塞住（表现为一直"正在上传"）。
                    let conn_dir = dir.clone();
                    std::thread::spawn(move || {
                        let _ = handle_upload(&mut stream, &conn_dir);
                    });
                }
                Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    std::thread::sleep(std::time::Duration::from_millis(80));
                }
                Err(_) => break,
            }
        }
    });

    if let Ok(mut guard) = SERVER.lock() {
        *guard = Some(ServerHandle {
            port: actual_port,
            stop,
            thread: Some(thread),
        });
    }

    Ok(LanInfo { ip, port: actual_port })
}

/// 停止接收服务并回收线程。
pub fn stop_server() -> Result<(), CoreError> {
    if let Ok(mut guard) = SERVER.lock() {
        if let Some(handle) = guard.take() {
            handle.stop.store(true, Ordering::Relaxed);
            if let Some(t) = handle.thread {
                let _ = t.join();
            }
        }
    }
    Ok(())
}

pub fn server_running() -> bool {
    match SERVER.lock() {
        Ok(guard) => guard.is_some(),
        Err(_) => false,
    }
}

/// 浏览器打开二维码时返回的上传页面。之前只接受 POST，浏览器 GET 直接 405，
/// 表现为扫码后「网站无法访问」，这里补上真正的上传界面。
pub fn upload_page_html() -> String {
    r#"<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>远程导入 · 妙妙小工具</title>
<style>
body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;margin:0;padding:32px;background:#f5f5f7;color:#1c1c1e}
.card{max-width:560px;margin:0 auto;background:#fff;border-radius:16px;padding:28px;box-shadow:0 8px 30px rgba(0,0,0,.08)}
h1{font-size:22px;margin:0 0 8px}p{color:#6e6e73;line-height:1.6;font-size:14px}
input[type=file]{display:block;width:100%;padding:12px;border:1px dashed #b0b0b8;border-radius:10px;margin:18px 0}
button{width:100%;padding:14px;border:0;border-radius:10px;background:#e64545;color:#fff;font-size:16px;font-weight:600;cursor:pointer}
button:disabled{background:#b0b0b8}#status{margin-top:16px;min-height:22px}
.ok{color:#2a7d3e}.err{color:#c62828}
</style>
</head>
<body>
<div class="card">
<h1>远程导入到妙妙小工具</h1>
<p>选择 zip / cbz / pdf / epub / 视频等文件，上传后 App 会自动导入书库。设备和本页需在同一 Wi-Fi。</p>
<input type="file" id="file" multiple>
<button id="go" onclick="upload()">上传</button>
<div id="status"></div>
</div>
<script>
async function upload(){
  const input=document.getElementById('file'), go=document.getElementById('go'), st=document.getElementById('status');
  if(!input.files.length){st.textContent='请先选择文件';st.className='err';return}
  go.disabled=true; go.textContent='上传中…'; st.textContent='';
  for(const f of input.files){
    st.textContent='正在上传：'+f.name;
    const fd=new FormData(); fd.append('file',f,f.name);
    try{
      const r=await fetch(location.href,{method:'POST',body:fd});
      const j=await r.json();
      if(!r.ok||!j.ok) throw new Error(j.error||'上传失败');
    }catch(e){st.textContent='上传失败：'+e.message;st.className='err';go.disabled=false;go.textContent='重试';return}
  }
  st.textContent='上传完成，请在 App 中查看导入结果'; st.className='ok';
  go.disabled=false; go.textContent='继续上传';
}
</script>
</body></html>"#
        .to_string()
}

/// 读取 Content-Length，浏览器上传必定携带；用于精确读完 body。
pub fn content_length(header: &str) -> Option<usize> {
    header
        .lines()
        .find(|l| l.to_ascii_lowercase().starts_with("content-length:"))
        .and_then(|l| l.split(':').nth(1))
        .and_then(|v| v.trim().parse().ok())
}

/// 从 `Content-Type: multipart/form-data; boundary=----xxx` 中提取边界。
pub fn extract_boundary(header: &str) -> Option<String> {
    let marker = "boundary=";
    let line = header
        .lines()
        .find(|l| l.to_ascii_lowercase().starts_with("content-type:") && l.contains(marker))?;
    let start = line.find(marker)? + marker.len();
    let rest = &line[start..];
    let end = rest
        .find(|c: char| c.is_whitespace() || c == ';')
        .unwrap_or(rest.len());
    let boundary = rest[..end].trim_matches('"');
    if boundary.is_empty() {
        None
    } else {
        Some(boundary.to_string())
    }
}

/// 从 multipart body 中取出第一个文件的字节与文件名。
/// 会正确跳过 part 自身的 `Content-Disposition` / `Content-Type` 头，
/// 避免把 multipart 头写进 zip 导致文件损坏。
pub fn multipart_payload<'a>(body: &'a [u8], boundary: &str) -> Option<(&'a [u8], String)> {
    let open = format!("--{}", boundary);
    let close = format!("\r\n--{}", boundary);
    let part_start = find_subslice(body, open.as_bytes())? + open.len();
    let after_start = &body[part_start..];
    let head_end = find_subslice(after_start, b"\r\n\r\n")? + 4;
    let head = String::from_utf8_lossy(&after_start[..head_end]).to_string();
    let filename = extract_filename(&head).unwrap_or_else(|| "upload.bin".to_string());
    let safe_name = filename
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or("upload.bin")
        .to_string();
    let content_start = part_start + head_end;
    let end_rel = find_subslice(&body[content_start..], close.as_bytes())?;
    Some((&body[content_start..content_start + end_rel], safe_name))
}

/// 处理一个 HTTP 连接：GET 返回上传页，POST 接收 multipart 文件。
fn handle_upload(stream: &mut std::net::TcpStream, save_dir: &str) -> std::io::Result<()> {
    let _ = stream.set_read_timeout(Some(std::time::Duration::from_secs(300)));
    let mut buf = Vec::<u8>::with_capacity(16 * 1024);
    let mut chunk = [0u8; 8192];
    let head_end;
    loop {
        let n = stream.read(&mut chunk)?;
        if n == 0 {
            return Ok(());
        }
        buf.extend_from_slice(&chunk[..n]);
        if let Some(pos) = find_subslice(&buf, b"\r\n\r\n") {
            head_end = pos + 4;
            break;
        }
        if buf.len() > 16 * 1024 {
            return Ok(());
        }
    }

    let header_text = String::from_utf8_lossy(&buf[..head_end]).to_string();
    let first_line = header_text.lines().next().unwrap_or("");
    if first_line.starts_with("GET ") || first_line.starts_with("HEAD ") {
        let html = upload_page_html();
        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n{}",
            html.len(),
            html
        );
        stream.write_all(response.as_bytes())?;
        return stream.flush();
    }
    if !first_line.starts_with("POST") {
        stream.write_all(b"HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")?;
        return stream.flush();
    }

    let boundary = match extract_boundary(&header_text) {
        Some(b) => b,
        None => {
            stream.write_all(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")?;
            return stream.flush();
        }
    };
    let close = format!("\r\n--{}", boundary);

    // 浏览器 fetch(FormData) 会带 Content-Length；按长度读完即可，
    // 不依赖结束边界的换行细节，也避免 keep-alive 下等待对端关闭。
    if header_text.to_ascii_lowercase().contains("expect: 100-continue") {
        stream.write_all(b"HTTP/1.1 100 Continue\r\n\r\n")?;
    }
    let expected = content_length(&header_text);
    let mut body = buf[head_end..].to_vec();
    match expected {
        Some(len) => {
            while body.len() < len {
                let n = stream.read(&mut chunk)?;
                if n == 0 {
                    break;
                }
                body.extend_from_slice(&chunk[..n]);
            }
            body.truncate(len);
        }
        None => {
            while find_subslice(&body, close.as_bytes()).is_none() {
                let n = stream.read(&mut chunk)?;
                if n == 0 {
                    break;
                }
                body.extend_from_slice(&chunk[..n]);
            }
        }
    }

    let (payload, safe_name) = match multipart_payload(&body, &boundary) {
        Some(v) => v,
        None => {
            stream.write_all(b"HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: 24\r\nConnection: close\r\n\r\n{\"ok\":false,\"error\":\"no file\"}")?;
            return stream.flush();
        }
    };
    let target = std::path::Path::new(save_dir).join(&safe_name);
    std::fs::write(&target, payload)?;

    let body = format!("{{\"ok\":true,\"file\":\"{}\"}}", safe_name);
    let response = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {}\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n{}",
        body.len(),
        body
    );
    stream.write_all(response.as_bytes())?;
    stream.flush()
}

fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || haystack.len() < needle.len() {
        return None;
    }
    haystack.windows(needle.len()).position(|w| w == needle)
}

fn extract_filename(header: &str) -> Option<String> {
    let marker = "filename=\"";
    let start = header.find(marker)? + marker.len();
    let rest = &header[start..];
    let end = rest.find('"')?;
    Some(rest[..end].to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extract_filename_from_header() {
        let h = "Content-Disposition: form-data; name=\"file\"; filename=\"comic.zip\"\r\n";
        assert_eq!(extract_filename(h).as_deref(), Some("comic.zip"));
    }

    #[test]
    fn find_subslice_basic() {
        assert_eq!(find_subslice(b"abc\r\n\r\nbody", b"\r\n\r\n"), Some(3));
        assert_eq!(find_subslice(b"abc", b"\r\n\r\n"), None);
    }

    #[test]
    fn upload_page_is_served() {
        let html = upload_page_html();
        assert!(html.contains("<input type=\"file\""));
        assert!(html.contains("fetch("));
    }

    #[test]
    fn multipart_boundary_and_payload() {
        let head = "Content-Type: multipart/form-data; boundary=----WebKitFormBoundaryABC\r\n";
        assert_eq!(
            extract_boundary(head).as_deref(),
            Some("----WebKitFormBoundaryABC")
        );
        let boundary = "----WebKitFormBoundaryABC";
        let body = format!(
            "--{b}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"book.zip\"\r\nContent-Type: application/zip\r\n\r\nPK\x03\x04binary\r\n--{b}--\r\n",
            b = boundary
        );
        let (payload, name) = multipart_payload(body.as_bytes(), boundary).unwrap();
        assert_eq!(name, "book.zip");
        assert_eq!(payload, b"PK\x03\x04binary");
    }

    #[test]
    fn local_ip_is_not_loopback() {
        // 有网络环境下应拿到非回环地址；CI 无网络时允许失败
        if let Ok(ip) = local_ip() {
            assert!(!ip.starts_with("127."));
        }
    }
}
