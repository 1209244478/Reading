use std::io::{Read, Write};
use std::net::TcpStream;
use std::time::Duration;

/// 端到端验证远程导入服务：GET 返回上传页，POST 正确落盘并返回 JSON。
#[test]
fn upload_page_and_multipart_post() {
    let dir = std::env::temp_dir().join("wrz_lan_http_test");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let info = reading_core::lan::start_server(0, dir.to_str().unwrap()).unwrap();

    // GET 上传页
    let mut get = TcpStream::connect(("127.0.0.1", info.port)).unwrap();
    get.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    get.write_all(b"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
        .unwrap();
    let mut page = Vec::new();
    get.read_to_end(&mut page).unwrap();
    let page = String::from_utf8_lossy(&page);
    assert!(page.contains("200 OK"), "GET 未返回 200: {page}");
    assert!(page.contains("远程导入"), "GET 未返回上传页: {page}");
    drop(get);

    // POST multipart 文件
    let boundary = "----WrzTestBoundary";
    let body = format!(
        "--{b}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.zip\"\r\nContent-Type: application/zip\r\n\r\nHELLO-WRZ\r\n--{b}--\r\n",
        b = boundary
    );
    let request = format!(
        "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Type: multipart/form-data; boundary={b}\r\nContent-Length: {len}\r\nConnection: close\r\n\r\n{body}",
        b = boundary,
        len = body.len()
    );
    let mut post = TcpStream::connect(("127.0.0.1", info.port)).unwrap();
    post.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    post.write_all(request.as_bytes()).unwrap();
    let mut response = Vec::new();
    post.read_to_end(&mut response).unwrap();
    let response = String::from_utf8_lossy(&response);
    assert!(response.contains("200 OK"), "POST 未返回 200: {response}");
    assert!(response.contains("a.zip"), "POST 响应缺少文件名: {response}");

    let saved = std::fs::read(dir.join("a.zip")).unwrap();
    assert_eq!(saved, b"HELLO-WRZ", "文件内容被 multipart 头污染: {:?}", saved);

    reading_core::lan::stop_server().unwrap();
    let _ = std::fs::remove_dir_all(&dir);
}
