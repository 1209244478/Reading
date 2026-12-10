//! Rust 与 Dart 之间传递的数据结构。字段统一 snake_case，与 Dart 侧手动解析保持一致。

use serde::{Deserialize, Serialize};

/// 扫描到的单个文件/目录条目。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct FileEntry {
    pub name: String,
    pub path: String,
    pub kind: FileKind,
    pub size: u64,
    /// Unix 毫秒时间戳
    pub modified: i64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum FileKind {
    Image,
    Archive,
    Pdf,
    Epub,
    Video,
    Audio,
    Directory,
    Other,
}

/// 一次目录扫描的汇总结果。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ScanResult {
    pub root: String,
    pub entries: Vec<FileEntry>,
    pub image_count: usize,
    pub video_count: usize,
}

/// 压缩包内部概览（V1 只读目录，不解压正文；正文解压在 V2 接入）。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ArchiveInfo {
    pub path: String,
    pub kind: String,
    pub entry_count: usize,
    /// 按自然排序后的前若干条目名
    pub preview: Vec<String>,
}

/// 转盘选项：名称 + 权重（权重 <= 0 视为禁用）。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct WeightedOption {
    pub label: String,
    pub weight: u32,
}

/// C ABI 返回的统一信封。ok=false 时 data 为 null，error 带可读信息。
#[derive(Debug, Serialize)]
pub struct Envelope<T: Serialize> {
    pub ok: bool,
    pub data: Option<T>,
    pub error: Option<String>,
}

impl<T: Serialize> Envelope<T> {
    pub fn success(data: T) -> Self {
        Self { ok: true, data: Some(data), error: None }
    }

    pub fn failure(message: impl Into<String>) -> Self {
        Self { ok: false, data: None, error: Some(message.into()) }
    }
}
