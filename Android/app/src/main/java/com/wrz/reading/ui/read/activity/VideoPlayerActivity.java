package com.wrz.reading.ui.read.activity;
import com.wrz.reading.app.AppServices;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.view.KeyEvent;
import android.view.View;
import android.view.WindowManager;
import android.widget.ArrayAdapter;
import android.widget.FrameLayout;
import android.widget.ImageButton;
import android.widget.ListView;
import android.widget.SeekBar;
import android.widget.TextView;
import android.widget.Toast;

import androidx.annotation.OptIn;
import androidx.appcompat.app.AlertDialog;
import androidx.media3.common.C;
import androidx.media3.common.Player;
import androidx.media3.common.Tracks;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.ui.PlayerView;

import com.wrz.reading.R;
import com.wrz.reading.app.MyApplication;
import com.wrz.reading.ui.read.data.VideoPlaylistStore;
import com.wrz.reading.ui.read.data.VideoProgressRepository;
import com.wrz.reading.ui.read.dlna.DlnaManager;
import com.wrz.reading.ui.read.dlna.DlnaRendererManager;
import com.wrz.reading.ui.read.model.Comic;
import com.wrz.reading.ui.read.model.ReadItem;
import com.wrz.reading.ui.read.utils.AudioTrackUtil;
import com.wrz.reading.ui.read.utils.FileUtils;
import com.wrz.reading.ui.read.view.dialog.PlayListDialog;
import com.wrz.reading.ui.read.wrzcast.WrzCastDevice;
import com.wrz.reading.ui.read.wrzcast.WrzCastDiscovery;
import com.wrz.reading.ui.read.wrzcast.WrzCastSender;

import org.fourthline.cling.model.meta.Device;

import java.io.File;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * 应用内视频播放器，使用 ExoPlayer 播放本地视频文件。
 * 通过 Intent 传入 EXTRA_VIDEO_PATH（文件路径）和 EXTRA_TITLE（标题，可选）。
 * 支持将本地视频投屏到智能电视（DLNA），或投屏到另一台安装了本应用的设备（WrzCast 私有协议）。
 * <p>职责拆分：播放进度持久化见 {@link VideoProgressRepository}，
 * 投屏进度轮询见 {@link CastPollingController}，手势交互见 {@link GestureHandler}。
 */
@SuppressWarnings({"rawtypes"})
@OptIn(markerClass = UnstableApi.class)
public class VideoPlayerActivity extends BaseVideoActivity
        implements CastPollingController.Host, GestureHandler.GestureHost {


    static final String TAG = "VideoPlayerActivity";

    /** 视频 Comic 主键 ID，传入后启用播放进度保存/恢复；不传则不持久化 */
    public static final String EXTRA_COMIC_ID = "comic_id";
    public static final String EXTRA_FROM_READ = "from_read";

    /** 快退/快进步长 */
    private static final long SEEK_STEP_MS = 10_000L;
    /** 拖动进度条后延迟执行 seek，避免连续按键时频繁 seek */
    private static final long SEEK_THROTTLE_MS = 180L;
    /** 投屏成功后延迟同步一次本机播放位置 */
    private static final long CAST_SEEK_SYNC_DELAY_MS = 5_000L;

    // ========================= 静态入口 =========================

    /** 播放本地视频（阅读页/合集页进入）；电视端走独立播放页 */
    public static void start(Activity activity, long comicId,
                             String videoPath, String videoTitle,
                             boolean isFromRead, int requestCode) {
        if (activity.getResources().getBoolean(R.bool.is_tv)) {
            TvVideoPlayerActivity.start(activity, videoPath, videoTitle, requestCode);
            return;
        }
        Intent intent = new Intent(activity, VideoPlayerActivity.class);
        intent.putExtra(EXTRA_COMIC_ID, comicId);
        intent.putExtra(EXTRA_VIDEO_PATH, videoPath);
        intent.putExtra(EXTRA_TITLE, videoTitle);
        intent.putExtra(EXTRA_FROM_READ, isFromRead);
        activity.startActivityForResult(intent, requestCode);
    }

    /** 以接收端模式启动（DLNA/WrzCast 控制点推送视频）；手机/电视分别走独立播放页 */
    public static boolean RenderStart(Context context,
                                      String uri, String castTitle, String castName) {
        if (context.getResources().getBoolean(R.bool.is_tv)) {
            return TvVideoPlayerActivity.RenderStart(context, uri, castTitle, castName);
        }
        return ReceiverVideoPlayerActivity.RenderStart(context, uri, castTitle, castName);
    }

    @Override
    public int getLayoutId() {
        return R.layout.activity_video_player;
    }

    // ========================= 播放器视图 =========================

    private TextView tv_name;
    /** 播放列表入口 */
    private View play_list;
    /** 顶栏音轨按钮：多音轨时显示（投屏中隐藏） */
    private View audio_track_button;
    private TextView tv_keep_watch;
    /** 右侧中部锁定按钮：锁定时仅保留此按钮用于解锁 */
    private ImageButton lock_button;
    /** 顶栏容器：锁定或投屏时整体隐藏 */
    private View playerTopBar;
    private boolean controlsLocked;

    /** PlayerView 控制器当前是否可见（PlayerView 未提供查询接口，自行维护） */
    private boolean controllerVisible = true;
    /** 黑屏观看前的屏幕亮度，用于恢复 */
    private float startBrightness;

    /** 手势提示浮层（由 GestureHandler 更新） */
    TextView gesture_indicator;

    // ========================= 投屏（发送端） =========================

    private DlnaManager dlnaManager;
    /** 当前选中的投屏设备（DLNA） */
    private Device device;
    /** WrzCast 发送端：私有协议连接与控制 */
    private WrzCastSender wrzCastSender;
    /** WrzCast 设备发现（打开设备弹窗时启动） */
    private WrzCastDiscovery wrzCastDiscovery;
    /** 当前选中的投屏设备（WrzCast） */
    private WrzCastDevice wrzCastDevice;
    /** 当前投屏是否经由 WrzCast 私有协议（false 表示 DLNA） */
    private boolean castViaWrzCast = false;
    private AlertDialog deviceDialog;
    private ArrayAdapter<String> deviceAdapter;
    /** 设备列表条目：DLNA 与 WrzCast 设备统一展示 */
    private final List<CastTarget> castTargets = new ArrayList<>();

    private View cast_button;
    private FrameLayout cast_control_panel;
    private TextView cast_device_name;
    private TextView cast_title;
    private TextView cast_current_time;
    private TextView cast_duration;
    private SeekBar cast_seekbar;
    private ImageButton cast_play_pause;
    private ImageButton cast_stop;
    /** 投屏浮层"音轨"入口：多音轨视频投屏后显示（重封装后重投） */
    private TextView cast_audio_track;

    // 投屏状态
    boolean isCasting = false;
    private boolean isCastPaused = false;
    /** 最后一次轮询到的投屏进度，用于退出投屏时恢复本机播放位置 */
    private long lastCastPositionMs = 0;
    private long castDurationMs = 0;
    /** 用户正在拖动投屏进度条时不更新进度（避免抖动） */
    private boolean isUserSeeking = false;
    /** 投屏进度条由遥控器方向键改变时的待执行 seek */
    private long pendingCastSeekMs;

    // 投屏音轨选择
    /** 播放器侧（本地/接收）是否存在多条可播音轨（决定顶栏音轨按钮显隐） */
    private boolean localAudioSelectable = false;
    /** 投屏模式：当前文件探测到的音轨列表（>1 条时非空，null 表示单音轨/未探测） */
    private List<AudioTrackUtil.TrackInfo> castAudioTracks;
    /** 投屏模式：当前投出的音轨索引，-1 表示原文件默认音轨 */
    private int castAudioTrackIndex = -1;
    /** 投屏目标为重封装临时文件（onCastStarted 时跳过重新探测并保留音轨选择） */
    private boolean castingRemuxedFile = false;
    /** 重封装进度弹窗 */
    private AlertDialog remuxDialog;

    // ========================= 播放状态与数据 =========================

    /** 当前视频对应的 Comic 主键，-1 表示未传入（不持久化进度） */
    private long comicId = -1L;
    boolean isFromRead = false;

    // ========================= 控制器与线程 =========================

    /** 播放进度仓库：restoreProgress/saveProgress 的 DB 读写（ui/read/data） */
    private final VideoProgressRepository progressRepository = new VideoProgressRepository();

    /** 投屏进度轮询控制器：轮询 + 超时重试 + 进度缓存 */
    private final CastPollingController castPollingController = new CastPollingController(this);

    /** 手势处理组件：双击/长按/滑动 seek/亮度/音量/手势提示 */
    private final GestureHandler gestureHandler = new GestureHandler(this, this, mainHandler);



    // ========================= 播放器相关 =========================

    // ========================= 播放器回调 =========================

    @Override
    protected void onPlaybackStateChanged(int playbackState) {
        if (playbackState == Player.STATE_ENDED) {
            PlayNextVideo();
        }
    }

    @Override
    protected void onTracksChanged(Tracks tracks) {
        // 多音轨时显示顶栏音轨按钮（投屏模式由探测结果控制）
        updateLocalAudioTrackButton(tracks);
    }

    @Override
    protected void onMediaTitleChanged(String title) {
        if (tv_name != null) {
            tv_name.setText(title);
        }
    }

    /**
     * 顶栏/锁定按钮跟随播放器控制器显隐；锁定时只保留锁定按钮。
     */
    private void onControllerVisibilityChanged(int visibility) {
        controllerVisible = visibility == View.VISIBLE;
        int contentVisibility = controlsLocked ? View.GONE : visibility;
        tv_name.setVisibility(contentVisibility);
        cast_button.setVisibility(contentVisibility);
        audio_track_button.setVisibility(
                localAudioSelectable ? contentVisibility : View.GONE);
        play_list.setVisibility(contentVisibility);
        if (playerTopBar != null) {
            playerTopBar.setVisibility(controlsLocked ? View.GONE : visibility);
        }
        if (lock_button != null) {
            lock_button.setVisibility(controlsLocked ? View.VISIBLE : visibility);
        }
    }

    /**
     * 播放下一个视频
     */
    @Override
    public void PlayNextVideo() {
        VideoPlaylistStore.PlaylistProvider source = VideoPlaylistStore.get();
        if (source == null) {
            return;
        }
        if (isFromRead) {
            playNextSubFile(source.getSubFiles());
            return;
        }
        List<Comic> display = source.getDisplayComics();
        if (display.isEmpty()) {
            return;
        }
        saveProgress();
        playNextComic(getComicIndex(comicId), display);
    }

    /** 阅读目录连播：播放下一个子文件 */
    private void playNextSubFile(List<ReadItem> subFiles) {
        if (subFiles == null || subFiles.isEmpty()) {
            return;
        }
        int index = getNextSubIndex();
        if (index == -1 || subFiles.get(index) == null) {
            return;
        }
        switchToSubFile(comicId, subFiles.get(index).getFile());
    }

    /** 从 index 之后找第一个可播放项；到末尾或未在列表中时回到列表开头 */
    private void playNextComic(int index, List<Comic> display) {
        if (index < 0) {
            switchToComic(display.get(0));
            return;
        }
        for (int next = index + 1; next < display.size(); next++) {
            Comic comic = display.get(next);
            if (FileUtils.isVideoFile(comic.getPath()) || FileUtils.isMusicFile(comic.getPath())) {
                switchToComic(comic);
                return;
            }
        }
        switchToComic(display.get(0));
    }

    /**
     * 从 DB 读取上次保存的播放位置并 seekTo（DB 读写见 VideoProgressRepository）
     */
    private void restoreProgress() {
        if (!FileUtils.isMusicFile(videoPath)) {
            progressRepository.restore(comicId, videoTitle, isFromRead, finalPos -> {
                if (player != null) {
                    player.seekTo(finalPos);
                }
            });
        }
    }

    /**
     * 保存当前播放进度到 DB（投屏中不保存本地进度，DB 读写见 VideoProgressRepository）
     */
    private void saveProgress() {
        if (comicId == -1L || player == null) return;
        progressRepository.save(comicId, videoTitle, player.getCurrentPosition(), player.getDuration(),
                isFromRead, isCasting, castDurationMs);
    }

    /**
     * 获取下一个视频 index（阅读目录连播用）。
     *
     * @return -1 表示当前文件不在目录中，或当前文件不是视频（不连播）；
     *         已是最后一个条目时返回当前 index（保持原有“重播当前”行为）
     */
    public int getNextSubIndex() {
        VideoPlaylistStore.PlaylistProvider source = VideoPlaylistStore.get();
        List<ReadItem> subFiles = source != null ? source.getSubFiles() : null;
        if (subFiles == null || subFiles.isEmpty()) {
            return -1;
        }
        int index = indexOfCurrentSubFile(subFiles);
        if (index == -1) {
            return -1;
        }
        // 仅以视频文件为起点连播，音乐/图片不进入视频连播
        if (!FileUtils.isVideoFile(subFiles.get(index).getFile().getName())) {
            return -1;
        }
        return index + 1 < subFiles.size() ? index + 1 : index;
    }

    private int indexOfCurrentSubFile(List<ReadItem> subFiles) {
        for (int i = 0; i < subFiles.size(); i++) {
            if (Objects.equals(videoPath, subFiles.get(i).getFile().getAbsolutePath())) {
                return i;
            }
        }
        return -1;
    }

    /**
     * 获取当前视频的列表位置
     *
     * @param comicId 当前视频的comicId
     * @return index
     */
    public int getComicIndex(long comicId) {
        VideoPlaylistStore.PlaylistProvider source = VideoPlaylistStore.get();
        List<Comic> display = source != null ? source.getDisplayComics() : null;
        if (display == null) {
            return -1;
        }
        int index = -1;
        for (int i = 0; i < display.size(); i++) {
            if (comicId == display.get(i).getId()) {
                index = i;
                break;
            }
        }
        return index;
    }

    // ========================= 投屏相关 =========================

    /**
     * 投屏目标：dlnaDevice 与 wrzDevice 二选一。
     */
    private static class CastTarget {
        final String name;
        final Device dlnaDevice;
        final WrzCastDevice wrzDevice;

        CastTarget(String name, Device dlnaDevice, WrzCastDevice wrzDevice) {
            this.name = name;
            this.dlnaDevice = dlnaDevice;
            this.wrzDevice = wrzDevice;
        }
    }

    /**
     * 投屏成功：显示浮层、停止本机播放、禁用 ExoPlayer 控制器、开始轮询
     */
    @SuppressLint("SetTextI18n")
    private void onCastStarted(String deviceName) {
        isCasting = true;
        isCastPaused = false;
        castDurationMs = 0;
        lastCastPositionMs = 0;
        cast_device_name.setText(getString(R.string.msg_casting_label, deviceName));
        cast_title.setText(videoTitle);
        cast_current_time.setText("0:00");
        cast_duration.setText("0:00");
        cast_seekbar.setProgress(0);
        cast_play_pause.setImageResource(android.R.drawable.ic_media_pause);

        cast_control_panel.setVisibility(View.VISIBLE);
        // 隐藏投屏按钮（投屏中不可切换设备，需先停止）
        cast_button.setVisibility(View.GONE);
        tv_name.setVisibility(View.GONE);
        play_list.setVisibility(View.GONE);
        audio_track_button.setVisibility(View.GONE);
        cast_audio_track.setVisibility(View.GONE);
        // 禁用 ExoPlayer 自带控制器，避免误操作本地播放（统一由浮层控制）
        player_view.setUseController(false);
        // 停止本机播放（保留位置，退出投屏时从电视端进度恢复）
        if (player != null) {
            player.pause();
        }
        // 开始轮询播放进度
        castPollingController.stopPoll();
        castPollingController.stopPollTimeOut();
        castPollingController.startPoll();
        // 音轨入口：重投的临时文件沿用已有选择；普通投屏则探测原文件音轨
        if (castingRemuxedFile) {
            castingRemuxedFile = false;
            cast_audio_track.setVisibility(View.VISIBLE);
        } else if (!castViaWrzCast) {
            // WrzCast 由接收端直接拉取原文件播放，不涉及发送端音轨重封装
            probeCastAudioTracks();
        }
    }

    /** 投屏浮层播放/暂停（本地播放控制见基类 togglePlayPause） */
    private void toggleCastPlayPause() {
        if (!isCasting) {
            return;
        }
        boolean pause = !isCastPaused;
        if (castViaWrzCast) {
            if (pause) {
                wrzCastSender.pause(wrzPauseCallback);
            } else {
                wrzCastSender.resumePlay(wrzResumeCallback);
            }
        } else {
            if (pause) {
                dlnaManager.pause(dlnaPauseCallback);
            } else {
                dlnaManager.resumePlay(dlnaResumeCallback);
            }
        }
    }

    /** 投屏暂停/继续成功后同步浮层按钮状态（主线程） */
    private void onCastPauseStateChanged(boolean paused) {
        isCastPaused = paused;
        cast_play_pause.setImageResource(paused
                ? android.R.drawable.ic_media_play
                : android.R.drawable.ic_media_pause);
    }

    private void showCastCommandError(int messageRes, String message) {
        runOnUiThread(() -> Toast.makeText(this,
                getString(messageRes, message), Toast.LENGTH_SHORT).show());
    }

    private final WrzCastSender.SimpleCallback wrzPauseCallback = new WrzCastSender.SimpleCallback() {
        @Override
        public void onSuccess() {
            runOnUiThread(() -> onCastPauseStateChanged(true));
        }

        @Override
        public void onFailure(String message) {
            showCastCommandError(R.string.msg_pause_failed, message);
        }
    };

    private final WrzCastSender.SimpleCallback wrzResumeCallback = new WrzCastSender.SimpleCallback() {
        @Override
        public void onSuccess() {
            runOnUiThread(() -> onCastPauseStateChanged(false));
        }

        @Override
        public void onFailure(String message) {
            showCastCommandError(R.string.msg_resume_failed, message);
        }
    };

    private final DlnaManager.SimpleCallback dlnaPauseCallback = new DlnaManager.SimpleCallback() {
        @Override
        public void onSuccess() {
            runOnUiThread(() -> onCastPauseStateChanged(true));
        }

        @Override
        public void onFailure(String message) {
            showCastCommandError(R.string.msg_pause_failed, message);
        }
    };

    private final DlnaManager.SimpleCallback dlnaResumeCallback = new DlnaManager.SimpleCallback() {
        @Override
        public void onSuccess() {
            runOnUiThread(() -> onCastPauseStateChanged(false));
        }

        @Override
        public void onFailure(String message) {
            showCastCommandError(R.string.msg_resume_failed, message);
        }
    };

    /**
     * 停止投屏，从电视端最后进度恢复本机播放
     */
    @Override
    public void stopCasting() {
        if (!isCasting) return;
        final long resumePos = lastCastPositionMs;
        if (castViaWrzCast) {
            wrzCastSender.stopCast();
        } else {
            dlnaManager.stopCast();
        }
        hideCastOverlay();
        Toast.makeText(this, getString(R.string.msg_cast_stopped), Toast.LENGTH_SHORT).show();
        // 恢复本机播放，跳到电视端最后进度
        if (player != null && !player.isPlaying()) {
            if (resumePos > 0) {
                player.seekTo(resumePos);
            }
            player.setPlayWhenReady(true);
        }
    }

    /**
     * 隐藏浮层并停止轮询
     */
    private void hideCastOverlay() {
        castPollingController.stopPoll();
        castPollingController.stopPollTimeOut();
        isCasting = false;
        isCastPaused = false;
        castViaWrzCast = false;
        wrzCastDevice = null;
        device = null;
        castDurationMs = 0;
        cast_control_panel.setVisibility(View.GONE);
        cast_audio_track.setVisibility(View.GONE);
        castAudioTracks = null;
        castAudioTrackIndex = -1;
        // 恢复投屏按钮
        cast_button.setVisibility(View.VISIBLE);
        tv_name.setVisibility(View.VISIBLE);
        play_list.setVisibility(View.VISIBLE);
        // 恢复 ExoPlayer 自带控制器
        player_view.setUseController(true);
        // 恢复本地音轨按钮显隐（多音轨时随控制器显示）
        if (player != null) {
            updateLocalAudioTrackButton(player.getCurrentTracks());
        }
    }


    /**
     * 弹出设备列表对话框（DLNA 与 WrzCast 设备统一展示）
     */
    private void showDeviceDialog() {
        ListView listView = new ListView(this);
        deviceAdapter = new ArrayAdapter<>(this,
                android.R.layout.simple_list_item_1, new ArrayList<>());
        listView.setAdapter(deviceAdapter);
        // 打开列表时主动触发一次搜索（DLNA + WrzCast）
        dlnaManager.startDiscovery();
        wrzCastDiscovery.start(wrzCastDeviceListener);
        refreshDeviceList();
        listView.setOnItemClickListener((parent, view, position, id) -> {
            if (position < castTargets.size()) {
                CastTarget target = castTargets.get(position);
                device = target.dlnaDevice;
                wrzCastDevice = target.wrzDevice;
                castViaWrzCast = target.wrzDevice != null;
                deviceDialog.dismiss();
                Toast.makeText(this, getString(R.string.msg_casting_to, target.name), Toast.LENGTH_SHORT).show();
                castToDevice(true);
            }
        });

        deviceDialog = new AlertDialog.Builder(this)
                .setTitle(getString(R.string.title_select_cast_device))
                .setMessage(getString(R.string.msg_cast_searching))
                .setView(listView)
                .setNegativeButton(getString(R.string.btn_cancel), null)
                .setOnDismissListener(d -> {
                    deviceAdapter = null;
                    deviceDialog = null;
                    wrzCastDiscovery.stop();
                })
                .create();
        deviceDialog.show();
    }

    /**
     * DLNA 设备列表变化时刷新对话框
     */
    private final DlnaManager.DeviceListener deviceListener = () ->
            runOnUiThread(VideoPlayerActivity.this::refreshDeviceList);

    /**
     * WrzCast 设备列表变化时刷新对话框（回调已切回主线程）
     */
    private final WrzCastDiscovery.Listener wrzCastDeviceListener =
            () -> runOnUiThread(VideoPlayerActivity.this::refreshDeviceList);

    /**
     * 刷新设备列表与对话框提示文案
     */
    private void refreshDeviceList() {
        if (deviceAdapter == null || deviceDialog == null || !deviceDialog.isShowing()) {
            return;
        }
        castTargets.clear();
        for (Device d : dlnaManager.getDevices()) {
            castTargets.add(new CastTarget(getDeviceName(d), d, null));
        }
        for (WrzCastDevice d : wrzCastDiscovery.getDevices()) {
            castTargets.add(new CastTarget(
                    getString(R.string.msg_wrzcast_device_name, d.name), null, d));
        }
        List<String> names = new ArrayList<>();
        for (CastTarget target : castTargets) {
            names.add(target.name);
        }
        deviceAdapter.clear();
        deviceAdapter.addAll(names);
        deviceAdapter.notifyDataSetChanged();
        deviceDialog.setMessage(castTargets.isEmpty()
                ? getString(R.string.msg_cast_search_no_device)
                : getString(R.string.msg_cast_found_devices, castTargets.size()));
    }

    /**
     * 当前投屏目标的显示名称（DLNA 设备名或 WrzCast 设备名）。
     */
    private String getCurrentCastTargetName() {
        if (castViaWrzCast && wrzCastDevice != null) {
            return getString(R.string.msg_wrzcast_device_name, wrzCastDevice.name);
        }
        return getDeviceName(device);
    }

    /**
     * 获取设备显示名称
     */
    private static String getDeviceName(Device device) {
        if (device == null) {
            return "";
        }
        try {
            String name = device.getDetails().getFriendlyName();
            if (name != null && !name.isEmpty()) {
                return name;
            }
        } catch (Exception e) {
            // ignore
        }
        return device.getDisplayString();
    }

    /**
     * DLNA 投屏结果回调
     */
    private final DlnaManager.CastListener dlnaCastListener = new DlnaManager.CastListener() {
        @Override
        public void onSuccess() {
            onCastSuccess();
        }

        @Override
        public void onFailure(String message) {
            onCastFailure(message);
        }
    };

    /**
     * WrzCast 投屏结果回调
     */
    private final WrzCastSender.CastListener wrzCastCastListener = new WrzCastSender.CastListener() {
        @Override
        public void onSuccess() {
            onCastSuccess();
        }

        @Override
        public void onFailure(String message) {
            onCastFailure(message);
        }
    };

    private void onCastSuccess() {
        runOnUiThread(() -> {
            Toast.makeText(VideoPlayerActivity.this,
                    getString(R.string.msg_cast_success), Toast.LENGTH_SHORT).show();
            onCastStarted(getCurrentCastTargetName());
            if (player != null && player.getCurrentPosition() > 0) {
                mainHandler.postDelayed(() ->
                        castSeek(player.getCurrentPosition()), CAST_SEEK_SYNC_DELAY_MS);
            }
        });
    }

    private void onCastFailure(String message) {
        runOnUiThread(() -> Toast.makeText(
                VideoPlayerActivity.this, getString(R.string.msg_cast_failed, message),
                Toast.LENGTH_LONG).show());
    }

    /**
     * 投屏到设备（本地视频）
     *
     * @param isChangeCast 是否改变了投屏设备，true:改变了投屏设备，false:还是原来的设备
     */
    @Override
    public void castToDevice(boolean isChangeCast) {
        long startPos = player != null ? player.getCurrentPosition() : 0;

        if (castViaWrzCast) {
            if (wrzCastDevice == null) {
                return;
            }
            wrzCastSender.cast(wrzCastDevice, new File(videoPath), videoTitle,
                    startPos, isChangeCast, wrzCastCastListener);
        } else {
            if (device == null) {
                return;
            }
            dlnaManager.cast(device, new File(videoPath), videoTitle,
                    startPos, isChangeCast, dlnaCastListener);
        }
    }

    // ========================= CastPollingController.Host 实现 =========================

    @Override
    public boolean isCasting() {
        return isCasting;
    }

    @Override
    public boolean isCastPaused() {
        return isCastPaused;
    }

    @Override
    public void setCastPaused(boolean paused) {
        isCastPaused = paused;
    }

    @Override
    public void setCastPlayPauseIcon(int resId) {
        cast_play_pause.setImageResource(resId);
    }

    @Override
    public boolean isUserSeeking() {
        return isUserSeeking;
    }

    @Override
    public long getCastDurationMs() {
        return castDurationMs;
    }

    @Override
    public void setCastDurationMs(long durationMs) {
        castDurationMs = durationMs;
    }

    @Override
    public void showCastDurationText(long durationMs) {
        cast_duration.setText(DlnaManager.formatTimeReadable(durationMs));
    }

    @Override
    public void showCastCurrentTimeText(long positionMs) {
        cast_current_time.setText(DlnaManager.formatTimeReadable(positionMs));
    }

    @Override
    public void updateCastSeekBarProgress(long positionMs) {
        if (castDurationMs <= 0) {
            return;
        }
        int progress = (int) (positionMs * cast_seekbar.getMax() / castDurationMs);
        cast_seekbar.setProgress(progress);
    }

    @Override
    public void setLastCastPositionMs(long positionMs) {
        lastCastPositionMs = positionMs;
    }

    @Override
    public void requestCastPlaybackInfo(DlnaManager.PlaybackInfoListener listener) {
        if (castViaWrzCast) {
            wrzCastSender.getPlaybackInfo(new WrzCastSender.PlaybackInfoListener() {
                @Override
                public void onResult(long positionMs, long durationMs, String transportState) {
                    listener.onResult(positionMs, durationMs, transportState);
                }

                @Override
                public void onFailure(String message) {
                    listener.onFailure(message);
                }
            });
        } else {
            dlnaManager.getPlaybackInfo(listener);
        }
    }


    // ========================= 生命周期 =========================

    @Override
    protected void onStart() {
        super.onStart();
        // 绑定 DLNA 服务并开始搜索设备（投屏发送）
        dlnaManager.bind(this);
        dlnaManager.setDeviceListener(deviceListener);
        dlnaManager.startDiscovery();

    }

    @Override
    protected void onStop() {
        super.onStop();
        dlnaManager.setDeviceListener(null);
        wrzCastDiscovery.stop();
    }

    @Override
    protected void onPause() {
        super.onPause();
        // 暂停轮询，Activity 不可见时无需刷新 UI
        castPollingController.stopPoll();
        castPollingController.stopPollTimeOut();
        // 保存播放进度（在 pause 之前取 currentPosition，避免被 reset）
        if (!isFinishing() && !isDestroyed()) {
            saveProgress();
        }
        if (player != null && !isCasting && !FileUtils.isMusicFile(videoPath)) {
            player.pause();
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (controlsLocked && lock_button != null) {
            // 锁屏状态下从后台返回时，防止播放器控制器重新露出
            if (playerTopBar != null) {
                playerTopBar.setVisibility(View.GONE);
            }
            lock_button.setVisibility(View.VISIBLE);
            player_view.hideController();
        }
        // 投屏中恢复轮询；未投屏则恢复本机播放
        if (isCasting) {
            castPollingController.startPoll();
        } else if (player != null) {
            player.setPlayWhenReady(true);
        }
    }

    @Override
    protected void onDestroy() {
        mainHandler.removeCallbacks(castSeekRunnable);
        gestureHandler.removeHintCallback();

        // 关闭重封装进度弹窗，避免窗口泄漏
        if (remuxDialog != null && remuxDialog.isShowing()) {
            try {
                remuxDialog.dismiss();
            } catch (Exception e) {
                // 异步回调时窗口可能已失效，忽略
            }
        }
        remuxDialog = null;

        dlnaManager.release();
        wrzCastSender.release();
        wrzCastDiscovery.stop();

        // 停止轮询、停止投屏、停止本地 HTTP 服务、解绑 DLNA 服务
        castPollingController.stopPoll();
        castPollingController.stopPollTimeOut();
        // 释放前再保存一次进度，覆盖 onPause 之后到退出之间的播放位置
        saveProgress();
        isCasting = false;

        boolean enabled = DlnaRendererManager.isReceiverEnabled(AppServices.get().app());
        if (enabled) {
            DlnaRendererManager.getInstance().reStart(AppServices.get().app());
        }
        // 由基类释放 ExoPlayer
        super.onDestroy();
    }

    // ========================= 初始化 & 配置 =========================

    @Override
    protected void onIntentParsed() {
        isFromRead = getIntent().getBooleanExtra(EXTRA_FROM_READ, false);
        comicId = getIntent().getLongExtra(EXTRA_COMIC_ID, -1L);

        // 播放本地视频时停止接收端服务（避免同时存在发送端和接收端）。
        // stop() 内含 unbindService/锁释放，必须在主线程调用，保持同步。
        // 其开头有 !started 短路，未开启接收端时几乎零耗时。
        DlnaRendererManager.getInstance().stop();

        if (videoPath == null || !new File(videoPath).exists()) {
            Toast.makeText(this, getString(R.string.msg_video_not_found), Toast.LENGTH_SHORT).show();
            finish();
        }
    }


    /**
     * 播放器有自定义手势与控制器显隐动画，不绑定全局按压缩放反馈
     */
    @Override
    protected boolean isPressFeedbackEnabled() {
        return false;
    }

    /**
     * 初始化所有View组件
     */
    @Override
    public void initView() {
        bindPlayerViews();
        bindCastViews();
        bindLockButton();

        dlnaManager = DlnaManager.getInstance();
        wrzCastSender = new WrzCastSender();
        wrzCastDiscovery = new WrzCastDiscovery(this);

        tv_keep_watch = findViewById(R.id.tv_keep_watch);
        setClick(R.id.tv_keep_black, v -> {
            visible(R.id.view_blank);
            startBrightness = getWindow().getAttributes().screenBrightness;
            applyBrightness(0f);
        });
        setClick(R.id.view_blank, v -> {
            gone(R.id.view_blank);
            applyBrightness(startBrightness);
        });

        // 提前创建播放器并开始 prepare：与剩余控件初始化并行，缩短首帧出现时间。
        // player_view 已在 bindPlayerViews() 绑定，videoPath 在 getIntentData() 已解析。
        // 路径无效时 onIntentParsed 已 finish()，此处不再初始化播放器，避免空源崩溃。
        if (!isFinishing() && videoPath != null) {
            initPlayer();
        }
    }

    private void bindPlayerViews() {
        tv_name = findViewById(R.id.tv_name);
        player_view = findViewById(R.id.player_view);
        playerTopBar = findViewById(R.id.player_top_bar);
        play_list = findViewById(R.id.play_list);
        audio_track_button = findViewById(R.id.audio_track_button);
        gesture_indicator = findViewById(R.id.gesture_indicator);
    }

    private void bindCastViews() {
        cast_button = findViewById(R.id.cast_button);
        cast_control_panel = findViewById(R.id.cast_control_panel);
        cast_device_name = findViewById(R.id.cast_device_name);
        cast_title = findViewById(R.id.cast_title);
        cast_current_time = findViewById(R.id.cast_current_time);
        cast_duration = findViewById(R.id.cast_duration);
        cast_seekbar = findViewById(R.id.cast_seekbar);
        cast_play_pause = findViewById(R.id.cast_play_pause);
        cast_stop = findViewById(R.id.cast_stop);
        cast_audio_track = findViewById(R.id.cast_audio_track);
    }

    private void bindLockButton() {
        lock_button = findViewById(R.id.lock_button);
        if (lock_button != null) {
            updateLockUi();
            setClick(lock_button, v -> toggleLock());
        }
    }

    private void applyBrightness(float b) {
        WindowManager.LayoutParams lp = this.getWindow().getAttributes();
        lp.screenBrightness = b;
        this.getWindow().setAttributes(lp);
    }

    /** 锁定/解锁按钮位于右侧中部：锁定时只有该按钮可操作 */
    private void toggleLock() {
        if (isCasting || lock_button == null) {
            return;
        }
        controlsLocked = !controlsLocked;
        updateLockUi();
        if (playerTopBar != null) {
            playerTopBar.setVisibility(controlsLocked ? View.GONE : View.VISIBLE);
        }
        if (controlsLocked) {
            player_view.hideController();
        } else {
            player_view.showController();
        }
        lock_button.setVisibility(View.VISIBLE);
    }

    private void updateLockUi() {
        if (lock_button == null) {
            return;
        }
        if (controlsLocked) {
            lock_button.setImageResource(R.drawable.ic_lock);
            lock_button.setContentDescription(getString(R.string.cd_unlock_screen));
        } else {
            lock_button.setImageResource(R.drawable.ic_lock_open);
            lock_button.setContentDescription(getString(R.string.cd_lock_screen));
        }
    }

    // ========================= GestureHandler.GestureHost =========================

    /** 手势宿主：锁定时吞掉所有手势，避免误触 */
    @Override
    public boolean isControlsLocked() {
        return controlsLocked;
    }

    @Override
    public ExoPlayer getPlayer() {
        return player;
    }

    @Override
    public PlayerView getPlayerView() {
        return player_view;
    }

    @Override
    public TextView getGestureIndicator() {
        return gesture_indicator;
    }

    @Override
    public void initData() {
        // 播放器数据在 getIntentData/configView 中初始化
    }


    @Override
    public void configView() {
        setupCastControlListeners();
        setupCastSeekBar();

        player_view.setControllerVisibilityListener(
                (PlayerView.ControllerVisibilityListener) this::onControllerVisibilityChanged);
        // 兜底：极端情况下 initView 未初始化播放器（如配置变更重建），此处补上
        if (player == null && !isFinishing() && videoPath != null) {
            initPlayer();
        }
        tv_name.setText(videoTitle);
        restoreProgress();

        // 手势交互：双击快进/退、横向滑动 seek、纵向滑动调亮度/音量
        gestureHandler.setupGestures();

        // 音轨选择：顶栏按钮 + 投屏浮层入口
        setupAudioTrackButton();

        setupPlaylistButton();
    }

    // =========== 普通模式（按钮事件 ===========

    /**
     * 绑定播放列表按钮，点击后弹出列表对话框，切换视频并自动投屏。
     */
    private void setupPlaylistButton() {
        setClick(play_list, v -> {
            saveProgress();
            VideoPlaylistStore.PlaylistProvider source = VideoPlaylistStore.get();
            List<Comic> playlist = source != null
                    ? source.getDisplayComics()
                    : new ArrayList<>();
            PlayListDialog dialog = new PlayListDialog(this, playlist);
            dialog.setListener(c -> {
                if (comicId != c.getId()) {
                    dialog.dismiss();
                    switchToComic(c);
                    if (isCasting) {
                        castToDevice(false);
                    }
                }
            });
            dialog.setOnSubItemClickListener((parentId, videoFile) -> {
                dialog.dismiss();
                switchToSubFile(parentId, videoFile);
            });
            dialog.show();
            dialog.setSubSelect(videoTitle);
            dialog.setCurrentId(comicId);
        });
    }

    // =========== 音轨选择（本地/接收：播放器切轨；投屏：重封装后重投） ===========

    /**
     * 绑定音轨入口点击：顶栏按钮走播放器切轨，投屏浮层入口走重封装重投
     */
    private void setupAudioTrackButton() {
        setClick(audio_track_button, v -> showPlayerAudioTrackDialog());
        setClick(cast_audio_track, v -> showCastAudioTrackDialog());
    }

    /**
     * 播放器 onTracksChanged 回调：多音轨时允许顶栏按钮随控制器显示（投屏中隐藏）
     */
    private void updateLocalAudioTrackButton(Tracks tracks) {
        localAudioSelectable = countSelectableAudioTracks(tracks) > 1;
        audio_track_button.setVisibility(
                localAudioSelectable && !isCasting ? View.VISIBLE : View.GONE);
    }

    /**
     * 投屏模式：后台探测当前文件音轨，多于一条时在浮层显示"音轨"入口
     */
    private void probeCastAudioTracks() {
        castAudioTracks = null;
        cast_audio_track.setVisibility(View.GONE);
        // WrzCast 接收端直接拉取原文件播放，音轨重封装仅适用于 DLNA
        if (castViaWrzCast || videoPath == null) {
            return;
        }
        final String path = videoPath;
        threadPool.execute(() -> {
            List<AudioTrackUtil.TrackInfo> tracks = AudioTrackUtil.getAudioTracks(path);
            runOnUiIfAlive(() -> {
                // 期间可能已停止投屏或切换视频，结果作废
                if (!isCasting || !path.equals(videoPath)) {
                    return;
                }
                if (tracks.size() > 1) {
                    castAudioTracks = tracks;
                    cast_audio_track.setVisibility(View.VISIBLE);
                }
            });
        });
    }

    /**
     * 投屏模式音轨选择：默认投原文件；指定音轨先重封装为单音轨临时文件再重投
     */
    private void showCastAudioTrackDialog() {
        if (castAudioTracks == null || castAudioTracks.isEmpty()) {
            return;
        }
        List<String> labels = new ArrayList<>();
        labels.add(getString(R.string.audio_track_default));
        for (int i = 0; i < castAudioTracks.size(); i++) {
            AudioTrackUtil.TrackInfo track = castAudioTracks.get(i);
            String display = (track.language != null && !track.language.isEmpty())
                    ? getString(R.string.audio_track_with_lang, i + 1, track.language)
                    : getString(R.string.audio_track_number, i + 1);
            labels.add(display);
        }
        int checked = castAudioTrackIndex + 1; // -1（默认）对应下标 0
        new AlertDialog.Builder(this)
                .setTitle(getString(R.string.title_select_audio_track))
                .setSingleChoiceItems(labels.toArray(new String[0]), checked, (dialog, which) -> {
                    dialog.dismiss();
                    handleCastAudioSelection(which - 1);
                })
                .setNegativeButton(getString(R.string.btn_cancel), null)
                .show();
    }

    /**
     * 应用投屏音轨选择。
     *
     * @param trackIndex -1=默认（直接重投原文件）；>=0=重封装该音轨后重投
     */
    private void handleCastAudioSelection(int trackIndex) {
        if (trackIndex == castAudioTrackIndex || device == null) {
            return;
        }
        if (trackIndex == -1) {
            castAudioTrackIndex = -1;
            castingRemuxedFile = false;
            recastToDevice(new File(videoPath));
            return;
        }
        final String srcPath = videoPath;
        final AtomicBoolean cancelled = new AtomicBoolean(false);
        remuxDialog = new AlertDialog.Builder(this)
                .setTitle(getString(R.string.title_processing_audio))
                .setMessage(getString(R.string.msg_remux_preparing, 0))
                .setNegativeButton(getString(R.string.btn_cancel), (d, w) -> cancelled.set(true))
                .setCancelable(true)
                .show();
        remuxDialog.setOnCancelListener(d -> cancelled.set(true));
        threadPool.execute(() -> {
            File outFile = AudioTrackUtil.getRemuxCacheFile(this, srcPath, trackIndex);
            boolean ok = outFile.length() > 0
                    || AudioTrackUtil.remuxWithAudioTrack(srcPath, trackIndex,
                    outFile.getAbsolutePath(), percent -> {
                        runOnUiIfAlive(() -> {
                            if (remuxDialog != null && remuxDialog.isShowing()) {
                                remuxDialog.setMessage(getString(R.string.msg_remux_preparing, percent));
                            }
                        });
                        return !cancelled.get();
                    });
            runOnUiIfAlive(() -> {
                if (remuxDialog != null) {
                    remuxDialog.dismiss();
                    remuxDialog = null;
                }
                if (!ok) {
                    if (!cancelled.get()) {
                        // 编码不兼容等原因失败：电视端保持原文件继续播放
                        Toast.makeText(this, getString(R.string.msg_remux_failed),
                                Toast.LENGTH_LONG).show();
                    }
                    return;
                }
                if (!isCasting || !srcPath.equals(videoPath)) {
                    // 期间已停止投屏或切换视频：缓存作废
                    AudioTrackUtil.clearRemuxCacheExcept(this, null);
                    return;
                }
                castAudioTrackIndex = trackIndex;
                // 只保留当前选中音轨的缓存，控制存储占用
                AudioTrackUtil.clearRemuxCacheExcept(this, outFile);
                castingRemuxedFile = true;
                recastToDevice(outFile);
            });
        });
    }

    /**
     * 用指定文件重投当前设备（换音轨），从电视端最后进度继续
     */
    private void recastToDevice(File videoFile) {
        final Device target = device;
        dlnaManager.cast(target, videoFile, videoTitle, lastCastPositionMs, true,
                new DlnaManager.CastListener() {
                    @Override
                    public void onSuccess() {
                        runOnUiThread(() -> {
                            Toast.makeText(VideoPlayerActivity.this,
                                    getString(R.string.msg_recast_audio_success),
                                    Toast.LENGTH_SHORT).show();
                            onCastStarted(getDeviceName(target));
                        });
                    }

                    @Override
                    public void onFailure(String message) {
                        runOnUiThread(() -> {
                            castingRemuxedFile = false;
                            Toast.makeText(VideoPlayerActivity.this,
                                    getString(R.string.msg_recast_audio_failed, message),
                                    Toast.LENGTH_LONG).show();
                            // 原投屏已被 Stop 打断，恢复本机播放兜底
                            hideCastOverlay();
                        });
                    }
                });
    }

    /**
     * 一级目录中切换到指定 Comic 对应的视频并开始播放。
     */
    private void switchToComic(Comic comic) {
        isFromRead = false;
        comicId = comic.getId();
        playLocalFile(comic.getPath(), comic.getTitle());
        restoreProgress();
    }

    /**
     * 切换到二级播放目录
     *
     * @param parentId  二级播放目录 父母 Id
     * @param videoFile 视频文件
     */
    private void switchToSubFile(long parentId, File videoFile) {
        isFromRead = true;
        comicId = parentId;
        playLocalFile(videoFile.getAbsolutePath(), videoFile.getName());
    }

    // =========== 公共事件 ===========

    /**
     * 绑定投屏相关按钮的点击事件：投屏按钮、返回观看、暂停/播放、停止投屏。
     */
    private void setupCastControlListeners() {
        setClick(cast_button, v -> {
            if (isCasting) {
                cast_control_panel.setVisibility(View.VISIBLE);
                cast_button.setVisibility(View.GONE);
                tv_name.setVisibility(View.GONE);
                play_list.setVisibility(View.GONE);
                player_view.setUseController(false);
            } else {
                showDeviceDialog();
            }
        });
        setClick(tv_keep_watch, v -> {
            player_view.setUseController(true);
            cast_control_panel.setVisibility(View.GONE);
            cast_button.setVisibility(View.VISIBLE);
        });
        setClick(cast_play_pause, v -> toggleCastPlayPause());
        setClick(cast_stop, v -> stopCasting());
    }

    private final Runnable castSeekRunnable = new Runnable() {
        @Override
        public void run() {
            if (castDurationMs > 0) {
                castSeek(pendingCastSeekMs);
            }
        }
    };

    /**
     * 绑定投屏 SeekBar 的拖动事件，用于控制电视端播放进度。
     */
    private void setupCastSeekBar() {
        cast_seekbar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override
            public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
                if (fromUser && castDurationMs > 0) {
                    long ms = progress * castDurationMs / seekBar.getMax();
                    cast_current_time.setText(DlnaManager.formatTimeReadable(ms));
                    // 遥控器方向键不会触发 onStopTrackingTouch，需节流后主动 seek
                    if (!isUserSeeking) {
                        pendingCastSeekMs = ms;
                        mainHandler.removeCallbacks(castSeekRunnable);
                        mainHandler.postDelayed(castSeekRunnable, SEEK_THROTTLE_MS);
                    }
                }
            }

            @Override
            public void onStartTrackingTouch(SeekBar seekBar) {
                isUserSeeking = true;
            }

            @Override
            public void onStopTrackingTouch(SeekBar seekBar) {
                isUserSeeking = false;
                mainHandler.removeCallbacks(castSeekRunnable);
                if (castDurationMs <= 0) return;
                long targetMs = seekBar.getProgress() * castDurationMs / seekBar.getMax();
                castSeek(targetMs);
            }
        });
    }

    /**
     * 投屏模式下 seek 到指定位置
     */
    private void castSeek(long targetMs) {
        if (castViaWrzCast) {
            wrzCastSender.seek(targetMs, new WrzCastSender.SimpleCallback() {
                @Override
                public void onSuccess() {
                    // 拖动后立即拉取一次进度
                    castPollingController.pollPlaybackInfo();
                }

                @Override
                public void onFailure(String message) {
                    Toast.makeText(VideoPlayerActivity.this,
                            getString(R.string.msg_seek_failed, message), Toast.LENGTH_SHORT).show();
                }
            });
            return;
        }
        String target = DlnaManager.formatTimeForSeek(targetMs);
        dlnaManager.seek(target, new DlnaManager.SimpleCallback() {
            @Override
            public void onSuccess() {
                // 拖动后立即拉取一次进度
                castPollingController.pollPlaybackInfo();
            }

            @Override
            public void onFailure(String message) {
                Toast.makeText(VideoPlayerActivity.this,
                        getString(R.string.msg_seek_failed, message), Toast.LENGTH_SHORT).show();
            }
        });
    }

    @Override
    public void goBack() {
        // 投屏中按返回键先停止投屏（不退出 Activity），再次按返回才退出
        if (isCasting) {
            stopCasting();
            return;
        }
        if (controllerVisible) {
            player_view.hideController();
            controllerVisible = false;
            return;
        }
        super.goBack();
    }

    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        if (event.getAction() == KeyEvent.ACTION_DOWN) {
            if (handleTvKey(event.getKeyCode())) {
                return true;
            }
        }
        return super.dispatchKeyEvent(event);
    }

    /** 设备列表/重封装弹窗展示时，播放器不拦截按键 */
    private boolean isDialogShowing() {
        return (deviceDialog != null && deviceDialog.isShowing())
                || (remuxDialog != null && remuxDialog.isShowing());
    }

    /** 手机/平板外接遥控器：OK 播放/暂停，左右快退/快进 10s，上下显示/隐藏控制栏。 */
    private boolean handleTvKey(int keyCode) {
        if (isDialogShowing()) {
            return false;
        }
        switch (keyCode) {
            case KeyEvent.KEYCODE_DPAD_CENTER:
            case KeyEvent.KEYCODE_ENTER:
            case KeyEvent.KEYCODE_NUMPAD_ENTER:
            case KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE:
                if (isCasting) {
                    toggleCastPlayPause();
                    return true;
                }
                if (player != null) {
                    if (player.isPlaying()) {
                        player.pause();
                    } else {
                        player.setPlayWhenReady(true);
                    }
                    player_view.showController();
                    return true;
                }
                return false;
            case KeyEvent.KEYCODE_DPAD_LEFT:
            case KeyEvent.KEYCODE_DPAD_RIGHT:
                if (isCasting) {
                    long target = lastCastPositionMs
                            + (keyCode == KeyEvent.KEYCODE_DPAD_RIGHT ? SEEK_STEP_MS : -SEEK_STEP_MS);
                    if (target < 0) {
                        target = 0;
                    }
                    if (castDurationMs > 0 && target > castDurationMs) {
                        target = castDurationMs;
                    }
                    castSeek(target);
                    return true;
                }
                if (player != null) {
                    long duration = player.getDuration();
                    long target = player.getCurrentPosition()
                            + (keyCode == KeyEvent.KEYCODE_DPAD_RIGHT ? SEEK_STEP_MS : -SEEK_STEP_MS);
                    if (target < 0) {
                        target = 0;
                    }
                    if (duration != C.TIME_UNSET && target > duration) {
                        target = duration;
                    }
                    player.seekTo(target);
                    player_view.showController();
                    return true;
                }
                return false;
            case KeyEvent.KEYCODE_DPAD_UP:
            case KeyEvent.KEYCODE_DPAD_DOWN:
                if (player_view != null && cast_control_panel.getVisibility() == View.GONE) {
                    if (controllerVisible) {
                        player_view.hideController();
                        controllerVisible = false;
                    } else {
                        player_view.showController();
                        controllerVisible = true;
                    }
                    return true;
                }
                return false;
            case KeyEvent.KEYCODE_MEDIA_REWIND:
                return handleTvKey(KeyEvent.KEYCODE_DPAD_LEFT);
            case KeyEvent.KEYCODE_MEDIA_FAST_FORWARD:
                return handleTvKey(KeyEvent.KEYCODE_DPAD_RIGHT);
            default:
                return false;
        }
    }


}