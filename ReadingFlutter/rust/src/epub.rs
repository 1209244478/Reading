//! EPUB 解析：解 zip → 找 OPF → 按 spine 顺序读章节 XHTML → 清洗为纯文本。
//! 纯 Rust 实现（zip 已在依赖中），不引入 regex，HTML 去标签用状态机线性扫描。

use crate::error::CoreError;
use serde::Serialize;
use std::collections::HashMap;
use std::io::Cursor;
use zip::ZipArchive;

/// 一个 EPUB 章节，字段对齐 Dart 侧 EpubChapter。
#[derive(Debug, Serialize, Clone)]
pub struct EpubChapter {
    pub title: String,
    pub content: String,
    pub index: usize,
}

/// 解析 EPUB 文件，返回按 spine 顺序排列的章节列表。
pub fn parse_epub(path: &str) -> Result<Vec<EpubChapter>, CoreError> {
    let bytes = std::fs::read(path)?;
    let cursor = Cursor::new(bytes);
    let mut archive = ZipArchive::new(cursor)
        .map_err(|e| CoreError::BrokenArchive(format!("EPUB 不是有效 zip: {}", e)))?;
    if archive.len() == 0 {
        return Err(CoreError::BrokenArchive("EPUB 文件为空".into()));
    }

    // 建立文件名索引：精确名 -> zip 内序号；basename -> 序号（兜底匹配）。
    let mut by_name: HashMap<String, usize> = HashMap::new();
    let mut by_base: HashMap<String, usize> = HashMap::new();
    for i in 0..archive.len() {
        let file = archive
            .by_index(i)
            .map_err(|e| CoreError::BrokenArchive(format!("读取 EPUB 条目失败: {}", e)))?;
        let name = file.name().to_string();
        by_name.entry(name.clone()).or_insert(i);
        let base = name.rsplit('/').next().unwrap_or(&name).to_string();
        by_base.entry(base).or_insert(i);
    }

    // 1. container.xml -> full-path
    let container_idx = by_name
        .get("META-INF/container.xml")
        .or_else(|| by_base.get("container.xml"))
        .copied()
        .ok_or_else(|| CoreError::BrokenArchive("缺少 META-INF/container.xml".into()))?;
    let container_text = read_entry_text(&mut archive, container_idx)?;
    let opf_path = extract_attr(&container_text, "full-path")
        .ok_or_else(|| CoreError::BrokenArchive("container.xml 缺少 full-path".into()))?;

    // 2. OPF -> manifest(id->href) + spine(idref 顺序)
    let opf_idx = by_name
        .get(&opf_path)
        .or_else(|| by_base.get(opf_path.rsplit('/').next().unwrap_or(&opf_path)))
        .copied()
        .ok_or_else(|| CoreError::BrokenArchive("找不到 OPF 文件".into()))?;
    let opf_text = read_entry_text(&mut archive, opf_idx)?;
    let manifest = parse_manifest(&opf_text);
    let spine = parse_spine(&opf_text);
    let opf_dir = match opf_path.rfind('/') {
        Some(i) => &opf_path[..i],
        None => "",
    };

    // 3. 按 spine 顺序读取章节
    let mut chapters = Vec::with_capacity(spine.len());
    for (i, idref) in spine.iter().enumerate() {
        let href = match manifest.get(idref) {
            Some(h) => h,
            None => continue,
        };
        let decoded = percent_decode(href);
        let full = if opf_dir.is_empty() {
            decoded.clone()
        } else {
            format!("{}/{}", opf_dir, decoded)
        };
        let base = decoded.rsplit('/').next().unwrap_or(&decoded);
        let idx = by_name
            .get(&full)
            .or_else(|| by_base.get(base))
            .copied();
        let html = match idx {
            Some(i) => read_entry_text(&mut archive, i)?,
            None => String::new(),
        };
        let title = extract_tag(&html, "title").unwrap_or_else(|| format!("第 {} 章", i + 1));
        let text = strip_html(&html);
        if text.trim().is_empty() {
            continue;
        }
        chapters.push(EpubChapter {
            title,
            content: text,
            index: i,
        });
    }

    if chapters.is_empty() {
        return Err(CoreError::BrokenArchive("EPUB 中没有可阅读的章节".into()));
    }
    Ok(chapters)
}

fn read_entry_text(
    archive: &mut ZipArchive<Cursor<Vec<u8>>>,
    index: usize,
) -> Result<String, CoreError> {
    let mut file = archive
        .by_index(index)
        .map_err(|e| CoreError::BrokenArchive(format!("读取 EPUB 条目失败: {}", e)))?;
    let mut bytes = Vec::new();
    std::io::Read::read_to_end(&mut file, &mut bytes)?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

/// 提取属性 name="value" 或 name='value'（大小写不敏感），状态机线性扫描。
fn extract_attr(text: &str, name: &str) -> Option<String> {
    let lower = text.to_ascii_lowercase();
    let needle = format!("{}=", name.to_ascii_lowercase());
    let mut from = 0usize;
    while let Some(rel) = lower[from..].find(&needle) {
        let i = from + rel + needle.len();
        let rest = &text[i..];
        let bytes = rest.as_bytes();
        let mut p = 0usize;
        while p < bytes.len() && (bytes[p] == b' ' || bytes[p] == b'\t') {
            p += 1;
        }
        if p >= bytes.len() || (bytes[p] != b'"' && bytes[p] != b'\'') {
            from = i;
            continue;
        }
        let quote = bytes[p];
        p += 1;
        let start = p;
        while p < bytes.len() && bytes[p] != quote {
            p += 1;
        }
        if p < bytes.len() {
            return Some(text[i + start..i + p].to_string());
        }
        from = i;
    }
    None
}

/// 解析 <item id="x" href="..." .../> 为 id -> href 映射。
fn parse_manifest(opf: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    let lower = opf.to_ascii_lowercase();
    let mut from = 0usize;
    while let Some(rel) = lower[from..].find("<item") {
        let start = from + rel;
        // 排除 <itemref
        let after = &lower[start + 5..];
        if after.starts_with("ref") {
            from = start + 5;
            continue;
        }
        let end = lower[start..]
            .find('>')
            .map(|e| start + e + 1)
            .unwrap_or(lower.len());
        let tag = &opf[start..end];
        if let (Some(id), Some(href)) = (extract_attr(tag, "id"), extract_attr(tag, "href")) {
            map.insert(id, href);
        }
        from = end;
    }
    map
}

/// 解析 <itemref idref="x" .../> 的 idref 顺序。
fn parse_spine(opf: &str) -> Vec<String> {
    let mut result = Vec::new();
    let lower = opf.to_ascii_lowercase();
    let mut from = 0usize;
    while let Some(rel) = lower[from..].find("<itemref") {
        let start = from + rel;
        let end = lower[start..]
            .find('>')
            .map(|e| start + e + 1)
            .unwrap_or(lower.len());
        let tag = &opf[start..end];
        if let Some(idref) = extract_attr(tag, "idref") {
            result.push(idref);
        }
        from = end;
    }
    result
}

/// 提取 <title>...</title> 的文本内容（大小写不敏感）。
fn extract_tag(html: &str, tag: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let open = format!("<{}", tag.to_ascii_lowercase());
    let close = format!("</{}>", tag.to_ascii_lowercase());
    let start = lower.find(&open)?;
    let content_start = lower[start..].find('>').map(|e| start + e + 1)?;
    let end = lower[content_start..].find(&close).map(|e| content_start + e)?;
    Some(html[content_start..end].trim().to_string())
}

/// 去 HTML 标签、还原常见实体、压缩空行。状态机线性扫描，
/// 先剔除 script/style 内容，再丢弃所有 <...> 标签。
fn strip_html(html: &str) -> String {
    let mut out = String::with_capacity(html.len());
    let mut skip_until: Option<&'static str> = None;
    let bytes = html.as_bytes();
    let lower = html.to_ascii_lowercase();

    let mut i = 0usize;
    while i < html.len() {
        // 正在跳过 script/style 区块内容
        if let Some(end_marker) = skip_until {
            if lower[i..].starts_with(end_marker) {
                skip_until = None;
                // 跳过结束标记本身（按 UTF-8 边界，标记是纯 ASCII）。
                i += end_marker.len();
            } else {
                let ch = html[i..].chars().next().unwrap();
                i += ch.len_utf8();
            }
            continue;
        }

        if bytes[i] == b'<' {
            let rest_lower = &lower[i..];
            if rest_lower.starts_with("<script") {
                skip_until = Some("</script>");
            } else if rest_lower.starts_with("<style") {
                skip_until = Some("</style>");
            } else if let Some(rel) = html[i..].find('>') {
                // 普通标签：br 换行、</p> 段落间隔，其余丢弃。
                let tag_end = i + rel;
                let tag = &lower[i..tag_end];
                if tag.starts_with("<br") {
                    out.push('\n');
                } else if tag.starts_with("</p") {
                    out.push_str("\n\n");
                }
                i = tag_end + 1;
                continue;
            }
            // 跳到 '>' 之后（若没有 '>' 则跳一个字符）
            if let Some(rel) = html[i..].find('>') {
                i = i + rel + 1;
            } else {
                i += 1;
            }
            continue;
        }

        let ch = html[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }

    let mut text = out;
    text = text
        .replace("&nbsp;", " ")
        .replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'");

    // 压缩 3 个以上连续换行为 2 个。
    let mut compact = String::with_capacity(text.len());
    let mut blank_run = 0usize;
    for c in text.chars() {
        if c == '\n' {
            blank_run += 1;
            if blank_run <= 2 {
                compact.push(c);
            }
        } else {
            blank_run = 0;
            compact.push(c);
        }
    }
    compact.trim().to_string()
}

/// 最小 percent 解码：把 %XX 还原为字节，UTF-8 无效时保留原样。
fn percent_decode(s: &str) -> String {
    if !s.contains('%') {
        return s.to_string();
    }
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(h), Some(l)) = (hex_val(bytes[i + 1]), hex_val(bytes[i + 2])) {
                out.push(h * 16 + l);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn hex_val(c: u8) -> Option<u8> {
    match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        b'A'..=b'F' => Some(c - b'A' + 10),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strip_html_去标签与实体() {
        let html = "<html><script>var a=1;</script><style>p{}</style><body><title>第一章</title><p>你好&nbsp;&amp;世界</p><br><p>第二段</p></body></html>";
        let text = strip_html(html);
        assert!(!text.contains("<"));
        assert!(!text.contains("var a"));
        assert!(text.contains("你好 &世界"));
        assert!(text.contains("第二段"));
    }

    #[test]
    fn extract_attr_双引号单引号() {
        assert_eq!(
            extract_attr(r#"<item id="x" href="a/b.xhtml"/>"#, "href"),
            Some("a/b.xhtml".into())
        );
        assert_eq!(
            extract_attr("<root full-path='OEBPS/content.opf'/>", "full-path"),
            Some("OEBPS/content.opf".into())
        );
    }

    #[test]
    fn manifest_spine_解析() {
        let opf = r#"<package><manifest><item id="c1" href="Text/c1.xhtml"/><item id="c2" href="Text/c2.xhtml"/></manifest><spine><itemref idref="c2"/><itemref idref="c1"/></spine></package>"#;
        let manifest = parse_manifest(opf);
        let spine = parse_spine(opf);
        assert_eq!(spine, vec!["c2", "c1"]);
        assert_eq!(manifest.get("c1").unwrap(), "Text/c1.xhtml");
        assert_eq!(manifest.get("c2").unwrap(), "Text/c2.xhtml");
    }

    #[test]
    fn percent_decode_还原中文() {
        assert_eq!(percent_decode("%E7%AC%AC1%E7%AB%A0.xhtml"), "第1章.xhtml");
    }
}
