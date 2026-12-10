//! 压缩包概览。V1 只读取内部目录用于生成封面预览与章节数；
//! V2 会在此基础上增加按需解压与缓存管理（对应旧项目 CompressionUtil / ZipUtils）。

use crate::error::CoreError;
use crate::models::ArchiveInfo;
use crate::scanner::natural_cmp;
use std::path::Path;

pub fn inspect_archive(input: &str) -> Result<ArchiveInfo, CoreError> {
    if input.trim().is_empty() {
        return Err(CoreError::EmptyInput);
    }
    let path = Path::new(input);
    let ext = path.extension()
        .and_then(|v| v.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();

    match ext.as_str() {
        "zip" | "cbz" => read_zip(input),
        "rar" | "cbr" | "7z" | "cb7" | "tar" | "gz" => Ok(ArchiveInfo {
            path: input.to_string(),
            kind: ext,
            entry_count: 0,
            preview: Vec::new(),
        }),
        other => Err(CoreError::UnsupportedArchive(other.to_string())),
    }
}

fn read_zip(input: &str) -> Result<ArchiveInfo, CoreError> {
    let file = std::fs::File::open(input)?;
    let mut archive = zip::ZipArchive::new(file)
        .map_err(|e| CoreError::BrokenArchive(e.to_string()))?;

    // 逐个取出条目并立即转为 String，避免 by_index 的借用逃出闭包。
    let image_exts = [".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".avif"];
    let mut names: Vec<String> = Vec::new();
    for i in 0..archive.len() {
        let entry = match archive.by_index(i) {
            Ok(e) => e,
            Err(_) => continue,
        };
        let name = entry.name().to_string();
        if name.ends_with('/') {
            continue;
        }
        if image_exts.iter().any(|ext| name.to_ascii_lowercase().ends_with(ext)) {
            names.push(name);
        }
    }

    names.sort_by(|a, b| natural_cmp(a, b));
    let count = names.len();

    Ok(ArchiveInfo {
        path: input.to_string(),
        kind: "zip".to_string(),
        entry_count: count,
        preview: names.into_iter().take(12).collect(),
    })
}

/// 把压缩包内的图片解压到 [out_dir]，返回按自然排序后的绝对路径列表。
///
/// 供 Flutter 图片阅读器使用：Dart 侧没有 zip 解码库，统一在 Rust 侧解压。
/// 安全措施：
/// - 拒绝含 `..` 绝对路径的条目，防止 zip slip 写出目标目录；
/// - 只解压图片扩展名，跳过目录与其它文件；
/// - 目标文件名去掉原始目录前缀（用序号 + 基名），避免同名覆盖与非法子目录。
pub fn extract_archive_images(
    input: &str,
    out_dir: &str,
) -> Result<Vec<String>, CoreError> {
    let path = Path::new(input);
    let ext = path.extension().and_then(|v| v.to_str()).unwrap_or("").to_ascii_lowercase();
    if ext != "zip" && ext != "cbz" {
        // rar/7z 需要额外解码器，当前只支持 zip/cbz。
        return Err(CoreError::UnsupportedArchive(ext));
    }
    let file = std::fs::File::open(input)?;
    let mut archive = zip::ZipArchive::new(file)
        .map_err(|e| CoreError::BrokenArchive(e.to_string()))?;

    std::fs::create_dir_all(out_dir)?;
    let out = Path::new(out_dir);
    let image_exts = [".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".avif", ".heic"];

    // 先收集安全的图片条目下标与名字，按原始路径自然排序后再顺序编号，
    // 避免用 zip 内部索引当序号导致「第10张排在第2张前面」。
    let mut pages: Vec<(usize, String)> = Vec::new();
    for i in 0..archive.len() {
        let entry = match archive.by_index(i) {
            Ok(e) => e,
            Err(_) => continue,
        };
        if entry.is_dir() {
            continue;
        }
        let name = entry.name().replace('\\', "/");
        // zip slip 防护：拒绝目录穿越 / 绝对路径。
        if name.starts_with('/') || name.split('/').any(|seg| seg == "..") {
            continue;
        }
        let lower = name.to_ascii_lowercase();
        if !image_exts.iter().any(|e| lower.ends_with(e)) {
            continue;
        }
        pages.push((i, name));
    }
    pages.sort_by(|a, b| natural_cmp(&a.1, &b.1));

    // 保留 zip 内的目录层级：章节由图片的直接父目录推导，
    // 所以不能像旧版那样把图片平铺重命名，否则子章节信息会丢失。
    let sanitize = |s: &str| -> String {
        s.chars()
            .map(|c| if c.is_alphanumeric() || c == '.' || c == '_' || c == '-' { c } else { '_' })
            .collect()
    };
    let mut extracted: Vec<String> = Vec::new();
    for (_, (zip_index, name)) in pages.into_iter().enumerate() {
        let mut entry = archive
            .by_index(zip_index)
            .map_err(|e| CoreError::BrokenArchive(e.to_string()))?;
        let (rel_dir, base) = match name.rsplit_once('/') {
            Some((dir, file)) => (dir, file),
            None => ("", name.as_str()),
        };
        let safe_dir = rel_dir
            .split('/')
            .filter(|seg| !seg.is_empty() && *seg != ".")
            .map(|seg| sanitize(seg))
            .collect::<Vec<_>>()
            .join("/");
        let dest_dir = if safe_dir.is_empty() {
            out.to_path_buf()
        } else {
            out.join(&safe_dir)
        };
        std::fs::create_dir_all(&dest_dir)?;
        let dest = dest_dir.join(sanitize(base));
        {
            let mut writer = std::fs::File::create(&dest)?;
            std::io::copy(&mut entry, &mut writer)?;
        }
        extracted.push(dest.to_string_lossy().into_owned());
    }
    Ok(extracted)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_unknown_extension() {
        let r = inspect_archive("book.txt");
        assert!(matches!(r, Err(CoreError::UnsupportedArchive(_))));
    }

    #[test]
    fn non_zip_formats_return_stub_info() {
        let r = inspect_archive("book.rar").unwrap();
        assert_eq!(r.kind, "rar");
        assert_eq!(r.entry_count, 0);
    }

    #[test]
    fn extract_zip_images_sorted_and_slip_safe() {
        use std::io::Write;
        let dir = std::env::temp_dir().join(format!("wrz_zip_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let zip_path = dir.join("comic.zip");
        {
            let file = std::fs::File::create(&zip_path).unwrap();
            let mut zip = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            zip.start_file("10.png", opts).unwrap();
            zip.write_all(b"img10").unwrap();
            zip.start_file("2.png", opts).unwrap();
            zip.write_all(b"img2").unwrap();
            // zip slip 条目必须被忽略
            zip.start_file("../evil.png", opts).unwrap();
            zip.write_all(b"evil").unwrap();
            zip.start_file("readme.txt", opts).unwrap();
            zip.write_all(b"text").unwrap();
            zip.finish().unwrap();
        }
        let out = dir.join("out");
        let images = extract_archive_images(zip_path.to_str().unwrap(), out.to_str().unwrap()).unwrap();
        assert_eq!(images.len(), 2, "只解压两张图片，跳过 txt 与路径穿越条目");
        assert!(images[0].ends_with("2.png"), "自然排序：2 在 10 之前");
        assert!(images[1].ends_with("10.png"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn extract_zip_preserves_directory_hierarchy() {
        use std::io::Write;
        let dir = std::env::temp_dir().join(format!("wrz_zip_dir_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let zip_path = dir.join("comic.zip");
        {
            let file = std::fs::File::create(&zip_path).unwrap();
            let mut zip = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            for name in [
                "第一章/1.png",
                "第二章/cover.png",
                "第二章/上/1.png",
                "第二章/下/1.png",
            ] {
                zip.start_file(name, opts).unwrap();
                zip.write_all(b"img").unwrap();
            }
            zip.finish().unwrap();
        }
        let out = dir.join("out");
        let images =
            extract_archive_images(zip_path.to_str().unwrap(), out.to_str().unwrap()).unwrap();
        assert_eq!(images.len(), 4);
        assert!(images.iter().any(|p| p.contains("第一章")), "保留一级目录");
        assert!(images.iter().any(|p| p.contains("第二章/上")), "保留子目录上");
        assert!(images.iter().any(|p| p.contains("第二章/下")), "保留子目录下");
        let cover = images.iter().find(|p| p.contains("cover")).unwrap();
        assert!(cover.contains("第二章"), "第二章自身图片直接位于第二章目录");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
