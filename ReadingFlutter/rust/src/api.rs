//! 对外 C ABI。所有函数：
//!   1. 不 panic（catch_unwind 兜底）
//!   2. 返回 JSON 信封 {"ok":bool,"data":...,"error":...}
//!   3. 返回的字符串必须用 core_free_string 释放，避免跨堆内存错误

use crate::archive::{extract_archive_images, inspect_archive};
use crate::epub::parse_epub;
use crate::error::CoreError;
use crate::lan;
use crate::models::{Envelope, WeightedOption};
use crate::random::{flip_coin, random_ints, weighted_pick};
use crate::scanner::scan_directory;
use serde::{Deserialize, Serialize};
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};

#[derive(Debug, Deserialize)]
struct RandomIntRequest {
    min: i64,
    max: i64,
    count: usize,
    seed: u64,
}

/// 把 Rust 字符串转为可交给 Dart 的裸指针；失败时返回错误信封。
fn to_ptr<T: Serialize>(value: T) -> *mut c_char {
    let json = serde_json::to_string(&value).unwrap_or_else(|e| {
        format!("{{\"ok\":false,\"data\":null,\"error\":\"{}\"}}", e)
    });
    match CString::new(json) {
        Ok(s) => s.into_raw(),
        Err(_) => CString::new("{\"ok\":false,\"data\":null,\"error\":\"输出含 NUL 字节\"}")
            .unwrap()
            .into_raw(),
    }
}

fn failure(message: &str) -> *mut c_char {
    to_ptr(Envelope::<serde_json::Value>::failure(message))
}

unsafe fn read_input(ptr: *const c_char) -> Result<String, CoreError> {
    if ptr.is_null() {
        return Err(CoreError::EmptyInput);
    }
    let s = CStr::from_ptr(ptr).to_str().map_err(|_| CoreError::InvalidUtf8)?;
    if s.trim().is_empty() {
        return Err(CoreError::EmptyInput);
    }
    Ok(s.to_string())
}

/// 释放由本库返回的字符串指针。Dart 侧每次调用后都必须调用。
#[no_mangle]
pub extern "C" fn core_free_string(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    unsafe {
        drop(CString::from_raw(ptr));
    }
}

/// 返回内核版本号，用于 Dart 侧确认原生库已正确加载。
#[no_mangle]
pub extern "C" fn core_version() -> *mut c_char {
    to_ptr(Envelope::success(env!("CARGO_PKG_VERSION")))
}

#[no_mangle]
pub extern "C" fn core_scan_directory(path: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { read_input(path) }?;
        scan_directory(&input).map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("扫描目录时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_inspect_archive(path: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { read_input(path) }?;
        inspect_archive(&input).map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("解析压缩包时内核发生异常"),
    }
}

/// 把 zip/cbz 内的图片解压到指定目录，返回自然排序后的图片路径数组。
/// 供 Flutter 图片阅读器读取压缩包漫画。
#[no_mangle]
pub extern "C" fn core_extract_archive(
    path: *const c_char,
    out_dir: *const c_char,
) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { read_input(path) }?;
        let dir = unsafe { read_input(out_dir) }?;
        let images = extract_archive_images(&input, &dir)?;
        Ok::<_, CoreError>(Envelope::success(images))
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("解压压缩包时内核发生异常"),
    }
}

/// 解析 EPUB 文件，返回章节数组 [{title, content, index}, ...]。
/// 供 Flutter EPUB 阅读器优先使用；Dart 侧保留 compute 降级路径。
#[no_mangle]
pub extern "C" fn core_parse_epub(path: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { read_input(path) }?;
        let chapters = parse_epub(&input)?;
        Ok::<_, CoreError>(Envelope::success(chapters))
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("解析 EPUB 时内核发生异常"),
    }
}

/// options_json: [{"label":"火锅","weight":3}, ...]
#[no_mangle]
pub extern "C" fn core_weighted_pick(options_json: *const c_char, seed: u64) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { read_input(options_json) }?;
        let options: Vec<WeightedOption> = serde_json::from_str(&input)?;
        weighted_pick(&options, seed).map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("权重抽取时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_flip_coin(seed: u64) -> *mut c_char {
    to_ptr(Envelope::success(flip_coin(seed)))
}

/// request_json: {"min":1,"max":100,"count":5,"seed":0}
#[no_mangle]
pub extern "C" fn core_random_ints(request_json: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { read_input(request_json) }?;
        let req: RandomIntRequest = serde_json::from_str(&input)?;
        random_ints(req.min, req.max, req.count, req.seed).map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("生成随机数时内核发生异常"),
    }
}

// ── V2 局域网服务 ──────────────────────────────────────────────

/// 探测本机局域网 IP。返回纯字符串。
#[no_mangle]
pub extern "C" fn core_local_ip() -> *mut c_char {
    let result = catch_unwind(|| lan::local_ip().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("探测局域网 IP 时内核发生异常"),
    }
}

/// 启动上传接收服务。port=0 表示系统自动分配端口。
/// save_dir 为接收文件保存目录。
#[no_mangle]
pub extern "C" fn core_start_upload_server(port: u16, save_dir: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let dir = unsafe { read_input(save_dir) }?;
        lan::start_server(port, &dir).map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("启动上传服务时内核发生异常"),
    }
}

/// 停止上传接收服务。
#[no_mangle]
pub extern "C" fn core_stop_upload_server() -> *mut c_char {
    let result = catch_unwind(|| lan::stop_server().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("停止上传服务时内核发生异常"),
    }
}

// ── V3 投屏 ──────────────────────────────────────────────────────

/// 启动设备扫描（DLNA + WrzCast），后台线程持续运行。
#[no_mangle]
pub extern "C" fn core_cast_start_discovery() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::start_discovery().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("启动设备扫描时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_cast_stop_discovery() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::stop_discovery().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("停止设备扫描时内核发生异常"),
    }
}

/// 返回当前发现的设备列表。
#[no_mangle]
pub extern "C" fn core_cast_devices() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::devices().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("读取设备列表时内核发生异常"),
    }
}

/// 选择投屏目标。device_id 来自设备列表。
#[no_mangle]
pub extern "C" fn core_cast_select(device_id: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let id = unsafe { read_input(device_id) }?;
        crate::cast::select_target(&id).map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("选择设备时内核发生异常"),
    }
}

/// request JSON: {"uri":"...","title":"...","position_ms":0}
#[no_mangle]
pub extern "C" fn core_cast_launch(request_json: *const c_char) -> *mut c_char {
    #[derive(Deserialize)]
    struct LaunchReq { uri: String, title: String, #[serde(default)] position_ms: i64 }
    let result = catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { read_input(request_json) }?;
        let req: LaunchReq = serde_json::from_str(&input)?;
        crate::cast::cast_uri(&req.uri, &req.title, req.position_ms).map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("开始投屏时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_cast_play() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::cast_play().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("播放指令时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_cast_pause() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::cast_pause().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("暂停指令时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_cast_seek(position_ms: i64) -> *mut c_char {
    let result = catch_unwind(|| crate::cast::cast_seek(position_ms).map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("拖动进度时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_cast_stop() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::cast_stop().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("停止投屏时内核发生异常"),
    }
}

/// 查询播放状态。
#[no_mangle]
pub extern "C" fn core_cast_status() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::cast_status().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("查询播放状态时内核发生异常"),
    }
}

// ── 接收端 ───────────────────────────────────────────────────────

/// 启动 WrzCast 接收端，name 为对外显示名称，返回实际 TCP 端口。
#[no_mangle]
pub extern "C" fn core_cast_start_receiver(name_json: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let name = unsafe { read_input(name_json) }?;
        crate::cast::start_receivers(&name).map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("启动接收端时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_cast_stop_receiver() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::stop_receivers().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("停止接收端时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_cast_receiver_info() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::receiver_info().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("读取接收端状态时内核发生异常"),
    }
}

/// 接收端本地停止当前媒体（不关闭接收服务）。
#[no_mangle]
pub extern "C" fn core_cast_receiver_stop_media() -> *mut c_char {
    let result = catch_unwind(|| {
        crate::cast::receiver_stop_media().map(Envelope::success)
    });
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("停止接收媒体时内核发生异常"),
    }
}

/// request JSON: {"position_ms":0,"duration_ms":0,"playing":true}
#[no_mangle]
pub extern "C" fn core_cast_receiver_progress(request_json: *const c_char) -> *mut c_char {
    #[derive(Deserialize)]
    struct ProgressReq { position_ms: i64, duration_ms: i64, playing: bool }
    let result = catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { read_input(request_json) }?;
        let req: ProgressReq = serde_json::from_str(&input)?;
        crate::cast::receiver_update_progress(req.position_ms, req.duration_ms, req.playing)
            .map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("同步接收进度时内核发生异常"),
    }
}

// ── 本地视频流服务 ───────────────────────────────────────────────

/// request JSON: {"port":0,"file_path":"..."}
/// 返回实际监听端口。
#[no_mangle]
pub extern "C" fn core_cast_start_stream(request_json: *const c_char) -> *mut c_char {
    #[derive(Deserialize)]
    struct StreamReq { #[serde(default)] port: u16, file_path: String }
    let result = catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { read_input(request_json) }?;
        let req: StreamReq = serde_json::from_str(&input)?;
        crate::cast::start_stream_server(req.port, &req.file_path).map(Envelope::success)
    }));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("启动视频流服务时内核发生异常"),
    }
}

#[no_mangle]
pub extern "C" fn core_cast_stop_stream() -> *mut c_char {
    let result = catch_unwind(|| crate::cast::stop_stream_server().map(Envelope::success));
    match result {
        Ok(Ok(env)) => to_ptr(env),
        Ok(Err(e)) => failure(&e.to_string()),
        Err(_) => failure("停止视频流服务时内核发生异常"),
    }
}
