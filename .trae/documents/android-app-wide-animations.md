# 全局动画方案：按钮反馈 + 页面跳转/返回转场

## Context
Reading（原生 Android 漫画/阅读 app，Java，minSdk 27，MaterialComponents 主题）目前没有任何 Activity 转场动画（无 overridePendingTransition、主题未配置 windowAnimationStyle），按钮反馈依赖 MaterialButton/ripple 的变色，无按压缩放与回弹。目标：建立统一视觉语言的动画体系——

1. **按钮交互**：按下缩放（0.94，跟手 120ms）+ 释放回弹（OvershootInterpolator 弹性，200ms）+ 悬停微动效（鼠标/触控笔 hover 时放大 1.03，纯触摸设备不触发）
2. **页面跳转**：水平滑动 iOS push 风格（用户已选定）：新页从右侧滑入，旧页 30% 视差左移，300ms
3. **页面返回**：上述动画反向播放（slide_in_left / slide_out_right），形成连贯性

> 时长说明：页面转场 300ms（符合 0.3–0.5s 要求）；按钮按压属微动效，300ms+ 会明显迟钝，故采用 120/200ms 保证跟手，属业界标准。

## 技术选型（性能考量）
- 转场走**主题级 `android:windowAnimationStyle`**：一处配置全局生效（含系统返回键、finish()、goBack()），无需改任何 startActivity/finish 调用点；窗口层动画，GPU 加速，低端机无压力
- 按钮反馈用 **ViewPropertyAnimator**（复用静态 Interpolator，无每帧分配），以 `OnTouchListener` 返回 false 实现——不消费事件，click/ripple 正常触发
- 通过**视图树遍历 + RecyclerView OnChildAttachStateChangeListener** 自动绑定，不逐个改 76 处 setOnClickListener
- 无新依赖、无 manifest 改动

## 改动清单

### 1. 新增转场动画资源 `Android/app/src/main/res/anim/`（4 个新文件）
- `slide_in_right.xml`：translateX 100%→0 + alpha 0.6→1，300ms，`@android:interpolator/decelerate_quad`
- `slide_out_left.xml`：translateX 0→-30%（视差）+ alpha 1→0.6，300ms
- `slide_in_left.xml`：translateX -30%→0 + alpha 0.6→1，300ms
- `slide_out_right.xml`：translateX 0→100% + alpha 1→0.6，300ms

### 2. `res/values/themes.xml`
- 新增 `<style name="WindowAnimations.Reading">`：activityOpenEnter/Exit、activityCloseEnter/Exit 分别指向上列 4 个动画
- `Theme.Reading` 增加 `<item name="android:windowAnimationStyle">@style/WindowAnimations.Reading</item>`（Theme.ComicReader.FullScreen、FileSelectorTheme 继承自 Theme.Reading，自动生效；覆盖全部 10 个 Activity 的前进+返回）

### 3. 新增 `common/PressFeedback.java`（核心工具类）
```java
public final class PressFeedback {
    public static void applyTree(View root)   // 递归遍历绑定
    // 递归逻辑：
    //  - hasOnClickListeners() || isClickable() 且无既有 OnTouchListener 且非 WebView → apply(v)
    //  - 遇到 RecyclerView → 注册 OnChildAttachStateChangeListener，
    //    子 item attach 时自动 apply（覆盖 ComicAdapter 等全部列表 item，零逐个改动）
    //  - 已绑定视图跳过（幂等，无 tag 资源需求）
    private static void apply(View v)
    // setOnTouchListener: DOWN→scale 0.94/120ms/Decelerate；UP|CANCEL→scale 1.0/200ms/Overshoot(1.6)；return false
    // setOnHoverListener:  HOVER_ENTER→scale 1.03/150ms；HOVER_EXIT→scale 1.0/200ms
    // 静态复用 DecelerateInterpolator / OvershootInterpolator 实例
}
```
- 既有 OnTouchListener 的视图（ReaderPhotoView/PhotoView、ObservableWebView、ExoPlayer 手势区）自动跳过，不影响阅读/播放手势

### 4. 挂载点（每处 1 行调用）
| 文件 | 位置 | 调用 |
|---|---|---|
| `common/BaseActivity.java` | onCreate 末尾（configView 之后） | `PressFeedback.applyTree(getWindow().getDecorView())` |
| `common/BaseFragment.java` | onViewCreated 末尾（configViews 之后） | `PressFeedback.applyTree(parentView)` |
| `common/BaseDialog.java` | onCreate 末尾（initView 之后） | `PressFeedback.applyTree(parentView)`（覆盖 ChaptersDialog/ColorPickerDialog/PlayListDialog/MoveDialog） |
| `common/BaseBottomPopupView.java` | onCreate 末尾 | `PressFeedback.applyTree(this)` |
| `ui/main/popupView/RandomSettingPopup.java` | onCreate 末尾 | 同上（直接继承 BottomPopupView，不经过 BaseBottomPopupView） |
| `ui/main/popupView/EmojiPopup.java` | onCreate 末尾 | 同上 |
| `ui/main/popupView/ConfirmPopupView.java` | onCreate 末尾 | 同上（WeightChangePopup 继承它，自动覆盖） |

### 5. `res/navigation/nav_graph.xml`
`action_main_to_collectionDetail` 增加 `app:enterAnim/@anim/slide_in_right`、`exitAnim/@anim/slide_out_left`、`popEnterAnim/@anim/slide_in_left`、`popExitAnim/@anim/slide_out_right`——合集→详情 fragment 跳转与返回与 Activity 转场同一套视觉语言。底部 Tab 切换保持无动画（避免过度动画）。

## 不改动的部分
- 现有 `fadein/fadeout.xml`（EPubReaderFragment 工具栏显隐在用）、`result_highlight.xml`
- XPopup 自身的弹窗出入场动画、MaterialButton 主题涟漪（与缩放叠加，不冲突）
- 各 Activity 的 startActivity/finish 调用点（主题级动画自动覆盖，含 VideoPlayerActivity/ReaderActivity 等全屏页）

## 验证
1. 编译：`export JAVA_HOME=~/.gradle/jdks/jdk-21.0.12.1+1/Contents/Home && cd Android && ./gradlew assembleDebug`（JDK 21，见项目记忆）
2. 单测回归：`./gradlew testDebugUnitTest`（35 个既有测试应全过）
3. 设备/模拟器手测：
   - 漫画列表→阅读器（右滑入）→ 返回（左滑回），系统返回键与 Toolbar 返回均应有转场
   - 转盘/合集/设置各入口进出、合集详情 fragment 进入/返回
   - 按住任意按钮：按下缩小、松手回弹（带轻微过冲）；列表 item 点击同样有反馈；滚动列表时不应出现 item 卡在缩放态（ACTION_CANCEL 覆盖）
   - 阅读器双指缩放、视频播放器手势不受影响
   - EPUB 内 WebView 滚动无异常（已排除 WebView 绑定）
