//! reading_core —— 妙妙小工具 Rust 内核
//!
//! 职责边界（重要）：
//! - 做：文件扫描、压缩包目录解析、随机/权重算法、自然排序
//! - 不做：UI、数据库持久化、音视频解码、投屏协议栈（这些在 Flutter 层或 V2/V3）

pub mod api;
pub mod archive;
pub mod cast;
pub mod epub;
pub mod error;
pub mod lan;
pub mod models;
pub mod random;
pub mod scanner;

pub use error::CoreError;
pub use models::{ArchiveInfo, Envelope, FileEntry, FileKind, ScanResult, WeightedOption};
