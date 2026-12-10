//! 目录扫描：递归收集媒体文件，按类型分类并做自然语言排序。
//! 对应旧项目 FileUtils.getMediaFilesRecursive / FileSorter 的 Rust 实现。

use crate::error::CoreError;
use crate::models::{FileEntry, FileKind, ScanResult};
use std::path::Path;

const IMAGE_EXTS: &[&str] = &["jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "avif"];
const ARCHIVE_EXTS: &[&str] = &["zip", "cbz", "rar", "cbr", "7z", "cb7", "tar", "gz"];
const PDF_EXTS: &[&str] = &["pdf"];
const EPUB_EXTS: &[&str] = &["epub", "mobi"];
const VIDEO_EXTS: &[&str] = &["mp4", "mkv", "avi", "mov", "webm", "flv", "ts", "m4v"];
const AUDIO_EXTS: &[&str] = &["mp3", "flac", "aac", "m4a", "ogg", "wav"];

/// 比字典序更符合人类直觉的排序：数字按数值比较（第2话 < 第10话）。
pub fn natural_cmp(a: &str, b: &str) -> std::cmp::Ordering {
    use std::cmp::Ordering;
    let (mut ai, mut bi) = (a.chars().peekable(), b.chars().peekable());
    loop {
        match (ai.peek(), bi.peek()) {
            (None, None) => return Ordering::Equal,
            (None, Some(_)) => return Ordering::Less,
            (Some(_), None) => return Ordering::Greater,
            (Some(&x), Some(&y)) if x.is_ascii_digit() && y.is_ascii_digit() => {
                let mut na = String::new();
                let mut nb = String::new();
                while let Some(&d) = ai.peek() {
                    if !d.is_ascii_digit() { break; }
                    na.push(d);
                    ai.next();
                }
                while let Some(&d) = bi.peek() {
                    if !d.is_ascii_digit() { break; }
                    nb.push(d);
                    bi.next();
                }
                let va: u128 = na.parse().unwrap_or(0);
                let vb: u128 = nb.parse().unwrap_or(0);
                match va.cmp(&vb) {
                    Ordering::Equal => continue,
                    other => return other,
                }
            }
            (Some(&x), Some(&y)) => {
                let ord = x.cmp(&y);
                if ord != Ordering::Equal { return ord; }
                ai.next();
                bi.next();
            }
        }
    }
}

fn classify(ext: &str) -> FileKind {
    let e = ext.to_ascii_lowercase();
    if IMAGE_EXTS.contains(&e.as_str()) { FileKind::Image }
    else if ARCHIVE_EXTS.contains(&e.as_str()) { FileKind::Archive }
    else if PDF_EXTS.contains(&e.as_str()) { FileKind::Pdf }
    else if EPUB_EXTS.contains(&e.as_str()) { FileKind::Epub }
    else if VIDEO_EXTS.contains(&e.as_str()) { FileKind::Video }
    else if AUDIO_EXTS.contains(&e.as_str()) { FileKind::Audio }
    else { FileKind::Other }
}

/// 递归扫描目录。跳过隐藏文件与 `.DS_Store`，最多下潜 12 层防止异常目录树。
pub fn scan_directory(input: &str) -> Result<ScanResult, CoreError> {
    if input.trim().is_empty() {
        return Err(CoreError::EmptyInput);
    }
    let root = Path::new(input);
    if !root.exists() {
        return Err(CoreError::Io(std::io::Error::new(
            std::io::ErrorKind::NotFound,
            format!("路径不存在: {input}"),
        )));
    }

    let mut entries: Vec<FileEntry> = Vec::new();
    let mut image_count = 0usize;
    let mut video_count = 0usize;

    for item in walkdir::WalkDir::new(root)
        .follow_links(false)
        .max_depth(12)
        .into_iter()
        .filter_entry(|e| {
            e.file_name()
                .to_str()
                .map(|n| !n.starts_with('.') && n != "thumbs.db")
                .unwrap_or(false)
        })
        .filter_map(Result::ok)
    {
        if !item.file_type().is_file() {
            continue;
        }
        let name = item.file_name().to_string_lossy().into_owned();
        let ext = item.path()
            .extension()
            .and_then(|v| v.to_str())
            .unwrap_or("");
        let kind = classify(ext);
        if kind == FileKind::Other {
            continue;
        }
        if kind == FileKind::Image { image_count += 1; }
        if kind == FileKind::Video { video_count += 1; }

        let meta = item.metadata().ok();
        let path = item.path().to_string_lossy().into_owned();
        entries.push(FileEntry {
            name,
            path,
            kind,
            size: meta.as_ref().map(|m| m.len()).unwrap_or(0),
            modified: meta
                .as_ref()
                .and_then(|m| m.modified().ok())
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0),
        });
    }

    entries.sort_by(|a, b| natural_cmp(&a.name, &b.name));

    Ok(ScanResult {
        root: input.to_string(),
        entries,
        image_count,
        video_count,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn natural_sort_puts_2_before_10() {
        let mut v = vec!["第10话", "第2话", "第1话"];
        v.sort_by(|a, b| natural_cmp(a, b));
        assert_eq!(v, vec!["第1话", "第2话", "第10话"]);
    }

    #[test]
    fn empty_path_is_rejected() {
        assert!(scan_directory("   ").is_err());
    }
}
