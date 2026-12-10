# V3.0 迭代报告

> 日期：2026-12-08　版本：V3.0.0
> 基线：manifest_v2.0.json
> 范围调整（用户指定）：投屏**只做 DLNA + WrzCast**，砍掉 AirPlay。

## 一、本版新增页面（相对 V2）

| 页面 | 路由 | 说明 |
|---|---|---|
| 投屏设备选择 | `/cast/devices` | 扫描 DLNA(SSDP) + WrzCast(UDP) 设备，选择后启动本地流服务并下发投屏 |
| 接收投屏设置 | `/cast/receiver` | 开启 WrzCast 接收端，显示设备名/端口/状态 |
| 旧版数据迁移 | `/migrate` | 选择旧 `comic_database` / `wheel_database` 文件，合并进新版库 |

## 二、Rust 内核新增（cast.rs，约 1200 行）

- **DLNA**：SSDP M-SEARCH 发现 → 拉设备描述 XML → 提取 UDN/friendlyName/AVTransport controlURL；
  SOAP 调用 SetAVTransportURI / Play / Pause / Seek / Stop / GetPositionInfo
- **WrzCast**：完整复刻旧协议 —— UDP 47890 discover/announce、TCP 47891 逐行 JSON、
  requestId 配对、load/play/pause/seek/stop/status；接收端双线程（TCP accept + UDP 响应）
- **本地视频流服务**：std::net HTTP 服务，支持 Range 请求返回 206 Partial Content
- 全局会话用 Mutex 管理，所有网络线程可启停；C ABI 新增 16 个 `core_cast_*` 符号

## 三、TV 大屏模式增强

- 新增 `TvTokens`（新粗野主义配色：亮黄焦点/近直角/硬阴影），对应旧项目 colors_tv.xml
- `TvActionChip` / `TvFocusCard`：遥控器 OK/回车键激活、焦点放大 1.045 倍、硬阴影
- AppShell 的 TV 侧栏换成 TvActionChip + `TvFocusRoot`（OrderedTraversalPolicy）
- 书架卡片在 TV 宽度下自动切换为 TvFocusCard

## 四、数据迁移

- `MigrationService`：只读打开旧 Room SQLite，逐字段映射 camelCase → snake_case
- 文件存在性校验：源文件丢失的漫画自动跳过并计入警告
- Wheel 旧 Option 结构兼容 BLOB(Gson bytes)/TEXT(JSON)/List 三种存储
- 通过 `file_picker` 选择旧 db 文件（旧 App 私有目录不可直接访问）

## 五、本地导入修正（V3.0.1）

- 移除合集详情页的「输入文件夹路径」弹窗，改为系统文件选择器：
  - **选择文件（可多选）**：图片 / 压缩包 / PDF / EPUB / 视频，符合 Android SAF 授权模型
  - **选择文件夹**：桌面端或可直接读取的目录；手机受权限限制时给出改用多选文件的提示
- 新增 `LocalImportService`：选中的文件先复制到 `应用文档目录/library/import_*`，
  再交给 Rust/Dart 扫描器识别并入库，避免 SAF 临时路径在重启后失效。
- 文件名清洗 + 重名规避，复制过程显示进度，单文件失败不影响整批导入。

## 六、接收投屏播放页（V3.0.2）

- 修复「接受投屏只显示当前媒体、然后没了」：新增 `/cast/receive-player` 全屏接收播放器，
  收到 WrzCast `load` 后自动跳转并开始播放。
- 支持视频（video_player 网络流）与图片；播放/暂停、±10 秒、进度条、退出接收。
- 每秒把真实播放位置/时长/状态回写 Rust（`castReceiverProgress`），
  投屏方 `status` 能读到接收端真实进度。
- 接收端收到投屏方的 `play/pause/seek/stop` 后同步到本地播放器；媒体 URI 变化会自动切换。
- Rust 新增 `core_cast_receiver_stop_media`：本地退出播放时清空媒体但不关闭接收服务，
  仍可被局域网发现。

## 七、转盘功能补齐（V3.0.3）

修复「编辑后保存不生效」并补齐旧版转盘的全部 8 项能力：

1. **保存不生效**：根因是编辑页保存时把 `created_at` 写成当前时间，且返回列表后
   `wheelsProvider` 没有失效。现在 `saveWheel` 只更新可变列（保留创建时间），
   保存后统一 `invalidate(wheelsProvider / wheelTagsProvider / wheelProvider)`。
2. **点击后临时禁用选项**：旋转页点扇区或下方标签即可临时禁用 / 恢复；
   关闭「允许重复」后抽中的选项会自动禁用，全部抽完提示重置。齿轮初始禁用状态也可在编辑页设置。
3. **允许重复 / 使用权重 / 显示权重**：三个开关均已入库并在旋转页生效
   （`useWeight=false` 时等概率，`showWeight=true` 时在扇区显示 ×N）。
4. **我的转盘列表**：`/wheel` 改成列表页，展示表情、标题、子转盘数、选项数、标签，
   支持进入旋转、编辑、长按删除。
5. **转盘模板**：新增 `/wheel/templates`，12 个内置模板按 热门/美食/娱乐/学习/生活/决策 分类，
   点击即复制成自己的转盘。
6. **标签筛选用筛选 Chip**：编辑页增删标签，列表页多选标签过滤（取交集）。
7. **一个转盘多个子转盘**：`layers_json` 持久化，编辑页可增删/命名/换表情，
   旋转页用 Chip 切换并显示 `i/n`。
8. **表情符号**：转盘、子转盘、选项三级都可选表情；编辑页提供 40 个常用表情网格，
   旋转页与列表页显示表情。

数据库升级到 v3：为 `wheels` 增加 `subtitle / layers_json / tags_json /
allow_duplicates / use_weight / show_weight`，为 `wheel_templates` 增加
`category / emoji / subtitle / payload_json`，并用 `app_meta` 保证内置模板只播种一次。
旧数据通过 `options_json` 自动构造单子转盘，开关取兼容默认值。

## 八、验证结果

| 检查项 | 结果 |
|---|---|
| `cargo test` | 15/15 通过 |
| `cargo build --release` | 27 个 core_* 符号导出（含 17 个投屏） |
| `flutter analyze` | 0 error / 0 warning（36 info 为 SDK deprecated 提示） |
| `flutter test` | 五文件全绿，36 项全部通过（新增转盘逻辑 10 项） |
| `flutter build apk --release` | 成功，含三个 ABI 的 `libreading_core.so` |

## 九、决策与限制

- **AirPlay 已按用户要求砍掉**（旧项目的 Raop 原生库不迁移）
- **DLNA 接收端未实现**：V3 只做 DLNA 发送，接收端用 WrzCast（DLNA MediaRenderer 需系统级服务，
  跨端成本高）。设置页已明确说明。
- 投屏强依赖 Rust 原生库：未编译时 UI 显示明确提示，不像随机数/扫描有 Dart 降级。
- FFI 测试中不启动长驻网络服务（避免测试进程线程残留），仅验证无副作用的状态信封；
  真实启停已由 V2 的局域网服务测试覆盖同一套线程管理机制。

## 十、发布门禁检查

- [x] 新增页面已接入路由（/cast/devices、/cast/receiver、/migrate）
- [x] 占位文案/TODO 已清理
- [x] 五态处理：加载/空设备/错误/网络失败/内核未加载提示
- [x] 设计令牌统一（Material 令牌 + TvTokens 双体系）
- [x] 测试全绿 + bundle 构建成功
