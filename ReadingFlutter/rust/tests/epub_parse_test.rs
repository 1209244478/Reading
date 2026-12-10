//! 端到端验证 EPUB 解析：构造标准 EPUB（container + OPF + spine 章节），
//! 走完整解析链路，确认章节顺序、标题提取、HTML 清洗正确。

use std::io::Write;
use zip::{write::FileOptions, ZipWriter};

fn make_epub(path: &std::path::Path) {
    let file = std::fs::File::create(path).unwrap();
    let mut zip = ZipWriter::new(file);
    let opts = FileOptions::<()>::default();

    zip.start_file("mimetype", opts).unwrap();
    zip.write_all(b"application/epub+zip").unwrap();

    zip.start_file("META-INF/container.xml", opts).unwrap();
    zip.write_all(
        br#"<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#,
    )
    .unwrap();

    zip.start_file("OEBPS/content.opf", opts).unwrap();
    zip.write_all(
        br#"<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <manifest>
    <item id="c1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="c2"/><itemref idref="c1"/></spine>
</package>"#,
    )
    .unwrap();

    // spine 顺序是 c2 在前，验证按 spine 而非 manifest 顺序。
    zip.start_file("OEBPS/Text/ch2.xhtml", opts).unwrap();
    zip.write_all(
        "<html><head><title>第二章 起风了</title><style>p{}</style></head><body><p>这是&nbsp;第二章的内容</p></body></html>"
            .as_bytes(),
    )
    .unwrap();

    zip.start_file("OEBPS/Text/ch1.xhtml", opts).unwrap();
    zip.write_all(
        "<html><head><title>第一章</title></head><body><p>第一章内容</p><br><p>第二段</p></body></html>"
            .as_bytes(),
    )
    .unwrap();

    zip.finish().unwrap();
}

#[test]
fn parse_epub_end_to_end() {
    let path = std::env::temp_dir().join("wrz_epub_parse_test.epub");
    make_epub(&path);

    let chapters = reading_core::epub::parse_epub(path.to_str().unwrap()).unwrap();
    assert_eq!(chapters.len(), 2, "应有两章，实际 {}", chapters.len());

    // 按 spine 顺序：第二章在前
    assert_eq!(chapters[0].title, "第二章 起风了");
    assert!(chapters[0].content.contains("这是 第二章的内容"), "实体未还原: {}", chapters[0].content);
    assert!(!chapters[0].content.contains("p{}"), "style 内容未剔除");
    assert!(!chapters[0].content.contains("<"), "HTML 标签未清洗: {}", chapters[0].content);
    assert_eq!(chapters[0].index, 0);

    assert_eq!(chapters[1].title, "第一章");
    assert!(chapters[1].content.contains("第一章内容"));
    assert!(chapters[1].content.contains("第二段"));
    assert_eq!(chapters[1].index, 1);

    let _ = std::fs::remove_file(&path);
}

#[test]
fn parse_epub_missing_file_fails() {
    let result = reading_core::epub::parse_epub("/nonexistent/book.epub");
    assert!(result.is_err(), "不存在的文件应解析失败");
}
