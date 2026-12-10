//! 统一错误类型。所有对外 C ABI 函数捕获错误后序列化为 JSON 信封返回。

use thiserror::Error;

#[derive(Debug, Error)]
pub enum CoreError {
    #[error("输入不是合法的 UTF-8 字符串")]
    InvalidUtf8,

    #[error("输入为空")]
    EmptyInput,

    #[error("文件系统错误: {0}")]
    Io(#[from] std::io::Error),

    #[error("JSON 序列化错误: {0}")]
    Json(#[from] serde_json::Error),

    #[error("不支持的压缩包类型: {0}")]
    UnsupportedArchive(String),

    #[error("压缩包损坏或无法读取: {0}")]
    BrokenArchive(String),

    #[error("无效的权重配置: {0}")]
    InvalidWeight(String),
}
