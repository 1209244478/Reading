# V2.0 迭代报告

> 日期：2026-12-08　版本：V2.0.0
> 基线：V1.0（manifest 未落地文件，V1 页面集作为事实基线）

## 一、本版新增页面（相对 V1）

| 页面 | 路由 | 说明 |
|---|---|---|
| PDF 阅读器 | `/reader/:id`（内部分发） | flutter_pdfview，翻页 + 页码 |
| EPUB 阅读器 | `/reader/:id`（内部分发） | 纯 Dart 解析 OPF/spine，章节 + 字号 |
| 视频播放器 | `/reader/:id`（内部分发） | video_player，快进快退/倍速/锁屏/进度记忆 |
| 下载列表 | `/downloads` | 断点续传、暂停/继续/删除、URL 新建 |
| 远程导入 | `/remote-import/:collectionId` | Rust 局域网服务 + 二维码 + 轮询导入 |

## 二、内核新增能力

- Rust 新增 `lan` 模块：`local_ip()`（UDP 选路探测）、`start_server()`（std::net TCP multipart 接收）、`stop_server()`
- C ABI 从 7 个增至 10 个：`core_local_ip` / `core_start_upload_server` / `core_stop_upload_server`
- Dart 侧 `NativeBridge` / `CoreFacade` 同步扩展，含 Dart 降级实现

## 三、数据层变更

- DB 版本 1 → 2，新增 `download_tasks` 表，`comics` 加 `source_url` 字段
- `onUpgrade` 平滑升级，V1 用户数据不丢失
- 新增 `DownloadTask` 模型与五态状态机
- `DownloadEngine`：dio 流式写入 + Range 断点续传 + 进度 Stream

## 四、验证结果

| 检查项 | 结果 |
|---|---|
| `cargo test` | 11/11 通过 |
| `cargo build --release` | 成功，10 个 core_* 符号导出 |
| `flutter analyze` | 0 error / 0 warning（26 info 为 SDK deprecated 提示） |
| `flutter test` | 三个测试文件全绿：FFI 集成 7 + V2 逻辑 4 + V1 降级 5 |
| `flutter build bundle` | 成功 |

## 五、未映射端点 / 待办

- 无后端契约（纯本地应用），不适用 openapi 比对
- V3 待办：DLNA/AirPlay/WrzCast 投屏、TV 遥控器交互增强、旧版 Room 数据迁移
- 已知限制：
  - EPUB 当前为纯文本渲染（保留图片/样式的富文本放 V3）
  - 视频投屏入口未接（V3）
  - macOS 桌面运行需换 sqflite_common_ffi（V1/V2 目标 Android/iOS 不受影响）

## 六、发布门禁检查

- [x] 新增页面已接入路由
- [x] 占位文案/TODO 已清理（代码注释中的 V3 说明非用户可见文案）
- [x] 五态处理：加载(CircularProgressIndicator)/空态/错误(Text提示)/网络(下载失败态)/权限(降级提示)
- [x] 设计令牌统一（AppTokens）
- [x] 测试全绿 + bundle 构建成功
