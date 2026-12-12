package com.wrz.reading.ui.read.activity;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.res.Configuration;
import android.os.SystemClock;
import android.util.Log;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.SeekBar;
import android.widget.TextView;
import android.widget.Toast;

import androidx.annotation.NonNull;
import androidx.annotation.OptIn;
import androidx.media3.common.C;
import androidx.media3.common.Player;
import androidx.media3.common.Tracks;
import androidx.media3.common.VideoSize;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.ui.AspectRatioFrameLayout;

import com.wrz.reading.featureread.R;
import com.wrz.reading.ui.read.utils.VideoUtils;

import java.io.File;

/**
 * 电视端视频播放器（独立页面）。
 * 仅负责本地视频 / 接收端推流地址的播放与遥控器交互：
 * 标题卡、播放/暂停、±10s、进度条、音轨选择、返回。
 * 不包含投屏发送、Comic 进度存储/恢复、播放列表与自动连播。
 */
@OptIn(markerClass = UnstableApi.class)
public class TvVideoPlayerActivity extends BaseVideoActivity {

    static final String TAG = "TvVideoPlayerActivity";

    /** 快退/快进步长 */
    private static final long SEEK_STEP_MS = 10_000L;
    /** 控制台无操作后自动收起延时 */
    private static final long CONTROLS_HIDE_DELAY_MS = 6_000L;
    /** 控制台进度刷新间隔 */
    private static final long PROGRESS_INTERVAL_MS = 500L;
    /** 拖动进度条后延迟执行 seek，避免连续按键时频繁 seek */
    private static final long SEEK_THROTTLE_MS = 180L;
    /** 遥控器调整进度条后暂停自动刷新，避免进度条回跳到 seek 前的旧位置 */
    private static final long REMOTE_SEEK_HOLD_MS = 800L;

    /** 播放本地视频 */
    public static void start(Activity activity, String videoPath, String videoTitle, int requestCode) {
        Intent intent = new Intent(activity, TvVideoPlayerActivity.class);
        intent.putExtra(EXTRA_VIDEO_PATH, videoPath);
        intent.putExtra(EXTRA_TITLE, videoTitle);
        activity.startActivityForResult(intent, requestCode);
    }

    /** 接收端推流入口：电视端只播放控制点推送的地址，不提供投屏发送能力 */
    public static boolean RenderStart(Context context, String uri, String title, String casterName) {
        try {
            Intent intent = new Intent(context, TvVideoPlayerActivity.class);
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
            intent.putExtra(EXTRA_STREAM_URI, uri);
            intent.putExtra(EXTRA_TITLE, title);
            intent.putExtra(EXTRA_CASTER_NAME, casterName);
            context.startActivity(intent);
            return true;
        } catch (Exception e) {
            Log.w(TAG, "启动电视端接收播放失败", e);
        }
        return false;
    }

    private TextView tv_name;
    private TextView tvPlayPauseLabel;
    private TextView tvCurrentTime;
    private TextView tvDuration;
    private ImageView tvPlayState;
    private ImageView tvPlayPauseIcon;
    private SeekBar tvSeekbar;
    private View tvTopBar;
    private View tvControlPanel;
    private View tvBtnPlayPause;
    private View tvBtnRewind;
    private View tvBtnForward;
    private View tvBtnBack;
    private View audio_track_button;

    /** 控制台是否展开 */
    private boolean tvControlsVisible;
    /** 当前媒体是否存在多条可播音轨 */
    private boolean audioSelectable;
    private boolean tvSeekbarTracking;
    private long pendingTvSeekMs;
    /** 遥控器按左右键调整进度的保护窗口结束时间（uptimeMillis） */
    private long remoteSeekUntilMs;
    /** 最近一次视频尺寸：按原始宽高比约束 PlayerView，避免竖屏/旋转视频被拉伸 */
    private VideoSize lastVideoSize = VideoSize.UNKNOWN;

    // ========================= 初始化 =========================

    @Override
    public int getLayoutId() {
        return R.layout.activity_tv_video_player;
    }

    @Override
    protected void onIntentParsed() {
        if (!receiverMode && (videoPath == null || !new File(videoPath).exists())) {
            Toast.makeText(this, getString(R.string.msg_video_not_found), Toast.LENGTH_SHORT).show();
            finish();
        }
    }

    @Override
    public void initView() {
        player_view = findViewById(R.id.player_view);
        tv_name = findViewById(R.id.tv_name);
        tvTopBar = findViewById(R.id.tv_top_bar);
        tvControlPanel = findViewById(R.id.tv_control_panel);
        tvBtnPlayPause = findViewById(R.id.tv_btn_play_pause);
        tvBtnRewind = findViewById(R.id.tv_btn_rewind);
        tvBtnForward = findViewById(R.id.tv_btn_forward);
        tvBtnBack = findViewById(R.id.tv_btn_back);
        tvPlayState = findViewById(R.id.tv_play_state);
        tvPlayPauseIcon = findViewById(R.id.tv_play_pause_icon);
        tvPlayPauseLabel = findViewById(R.id.tv_play_pause_label);
        tvSeekbar = findViewById(R.id.tv_seekbar);
        tvCurrentTime = findViewById(R.id.tv_current_time);
        tvDuration = findViewById(R.id.tv_duration);
        audio_track_button = findViewById(R.id.audio_track_button);
        setupController();
    }

    @Override
    public void initData() {
        // 播放所需数据在 getIntentData / configView 中初始化
    }

    @Override
    public void configView() {
        // 接收模式：先确认投屏请求，接受后才初始化播放器
        if (receiverMode && !receiverConfirmHandled) {
            receiverConfirmHandled = true;
            showIncomingCastDialog(getIntentCasterName(), videoTitle, this::startPlayback);
            return;
        }
        startPlayback();
    }

    private void startPlayback() {
        initPlayer();
        tv_name.setText(videoTitle);
        showTvControls(false);
    }

    private void setupController() {
        setClick(tvBtnPlayPause, v -> {
            togglePlayPause();
            showTvControls(false);
        });
        setClick(tvBtnRewind, v -> {
            seekBy(-SEEK_STEP_MS);
            showTvControls(false);
        });
        setClick(tvBtnForward, v -> {
            seekBy(SEEK_STEP_MS);
            showTvControls(false);
        });
        setClick(tvBtnBack, v -> goBack());
        setClick(audio_track_button, v -> showPlayerAudioTrackDialog());
        tvSeekbar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override
            public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
                if (!fromUser) {
                    return;
                }
                long duration = durationMs();
                if (duration <= 0) {
                    return;
                }
                pendingTvSeekMs = progress * duration / seekBar.getMax();
                tvCurrentTime.setText(VideoUtils.formatTime(pendingTvSeekMs));
                // 遥控器连按方向键时，等按键稳定后再真正 seek，避免频繁 seek 卡顿
                mainHandler.removeCallbacks(seekRunnable);
                mainHandler.postDelayed(seekRunnable, SEEK_THROTTLE_MS);
            }

            @Override
            public void onStartTrackingTouch(SeekBar seekBar) {
                tvSeekbarTracking = true;
            }

            @Override
            public void onStopTrackingTouch(SeekBar seekBar) {
                tvSeekbarTracking = false;
                mainHandler.removeCallbacks(seekRunnable);
                seekTo(pendingTvSeekMs);
            }
        });
        player_view.setUseController(false);
        updatePlayPauseUi();
        updateProgressUi();
        applyVideoSizeFit();
    }

    // ========================= 播放器回调 =========================

    @Override
    protected void initPlayer() {
        super.initPlayer();
        // 竖屏视频在横屏电视上显示为左右黑边，而不是铺满拉伸
        player.setVideoScalingMode(C.VIDEO_SCALING_MODE_SCALE_TO_FIT);
        player_view.setResizeMode(AspectRatioFrameLayout.RESIZE_MODE_FIT);
    }

    @Override
    protected void onIsPlayingChanged(boolean isPlaying) {
        updatePlayPauseUi();
        if (isPlaying) {
            if (tvControlsVisible) {
                mainHandler.removeCallbacks(hideRunnable);
                mainHandler.postDelayed(hideRunnable, CONTROLS_HIDE_DELAY_MS);
            }
        } else {
            // 暂停时保持控制台，方便继续播放/拖动进度
            showTvControls(false);
        }
    }

    @Override
    protected void onPlaybackStateChanged(int playbackState) {
        if (playbackState == Player.STATE_READY) {
            updateProgressUi();
        } else if (playbackState == Player.STATE_ENDED) {
            // 电视端无自动连播：播放结束后展示控制台，便于重播或退出
            showTvControls(true);
        }
    }

    @Override
    protected void onTracksChanged(Tracks tracks) {
        updateAudioTrackButton(tracks);
    }

    @Override
    protected void onVideoSizeChanged(VideoSize videoSize) {
        lastVideoSize = videoSize;
        applyVideoSizeFit();
    }

    @Override
    protected void onSeekApplied(long positionMs, long durationMs) {
        showPosition(positionMs, durationMs);
    }

    @Override
    protected void onMediaTitleChanged(String title) {
        if (tv_name != null) {
            tv_name.setText(title);
        }
    }

    /**
     * 立即按目标位置刷新时间与进度条。
     * ExoPlayer 的 seek 是异步的，若此时读取 getCurrentPosition 会拿到旧位置，
     * 导致进度条回跳，因此这里直接使用目标位置渲染。
     */
    private void showPosition(long position, long duration) {
        long total = duration > 0 ? duration : durationMs();
        if (tvCurrentTime != null) {
            tvCurrentTime.setText(VideoUtils.formatTime(position));
        }
        if (tvDuration != null) {
            tvDuration.setText(VideoUtils.formatTime(total));
        }
        if (tvSeekbar != null && total > 0) {
            tvSeekbar.setProgress((int) Math.min(1000, position * 1000 / total));
        }
    }

    // ========================= 控制台 =========================

    private final Runnable progressRunnable = new Runnable() {
        @Override
        public void run() {
            if (!tvControlsVisible) {
                return;
            }
            // 遥控器刚调整过进度：等 seek 生效后再恢复自动刷新，避免进度条回跳
            if (SystemClock.uptimeMillis() >= remoteSeekUntilMs) {
                updateProgressUi();
            }
            mainHandler.postDelayed(this, PROGRESS_INTERVAL_MS);
        }
    };

    private final Runnable hideRunnable = new Runnable() {
        @Override
        public void run() {
            if (!tvControlsVisible) {
                return;
            }
            if (player != null && player.isPlaying()) {
                hideTvControls();
            }
        }
    };

    private final Runnable seekRunnable = new Runnable() {
        @Override
        public void run() {
            seekTo(pendingTvSeekMs);
        }
    };

    private void showTvControls(boolean focusPlayButton) {
        tvControlsVisible = true;
        tvTopBar.setVisibility(View.VISIBLE);
        tvControlPanel.setVisibility(View.VISIBLE);
        syncAudioTrackVisibility();
        updatePlayPauseUi();
        updateProgressUi();

        mainHandler.removeCallbacks(progressRunnable);
        mainHandler.post(progressRunnable);
        mainHandler.removeCallbacks(hideRunnable);
        mainHandler.postDelayed(hideRunnable, CONTROLS_HIDE_DELAY_MS);
        if (focusPlayButton && tvBtnPlayPause != null) {
            tvBtnPlayPause.requestFocus();
        }
    }

    private void hideTvControls() {
        tvControlsVisible = false;
        tvTopBar.setVisibility(View.GONE);
        tvControlPanel.setVisibility(View.GONE);
        mainHandler.removeCallbacks(progressRunnable);
        mainHandler.removeCallbacks(hideRunnable);
        if (player_view != null) {
            player_view.requestFocus();
        }
    }

    private void updateProgressUi() {
        if (tvSeekbar == null) {
            return;
        }
        long position = positionMs();
        long duration = durationMs();
        if (tvCurrentTime != null) {
            tvCurrentTime.setText(VideoUtils.formatTime(position));
        }
        if (tvDuration != null) {
            tvDuration.setText(VideoUtils.formatTime(duration));
        }
        if (!tvSeekbarTracking && SystemClock.uptimeMillis() >= remoteSeekUntilMs
                && duration > 0) {
            tvSeekbar.setProgress((int) Math.min(1000, position * 1000 / duration));
        }
    }

    private void updatePlayPauseUi() {
        boolean playing = player != null && player.isPlaying();
        if (tvPlayPauseIcon != null) {
            tvPlayPauseIcon.setImageResource(playing
                    ? R.drawable.ic_tv_pause : R.drawable.ic_tv_play);
        }
        if (tvPlayPauseLabel != null) {
            tvPlayPauseLabel.setText(playing
                    ? R.string.tv_action_pause : R.string.tv_action_play);
        }
        if (tvPlayState != null) {
            tvPlayState.setImageResource(R.drawable.ic_tv_play);
            tvPlayState.setVisibility(playing ? View.GONE : View.VISIBLE);
        }
    }

    // ========================= 音轨 =========================

    /**
     * 多音轨时显示音轨入口（随控制台一起显隐）
     */
    private void updateAudioTrackButton(Tracks tracks) {
        audioSelectable = countSelectableAudioTracks(tracks) > 1;
        syncAudioTrackVisibility();
    }

    private void syncAudioTrackVisibility() {
        if (audio_track_button != null) {
            audio_track_button.setVisibility(audioSelectable ? View.VISIBLE : View.GONE);
        }
    }

    // ========================= 遥控器交互 =========================

    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        if (event.getAction() == KeyEvent.ACTION_DOWN) {
            if (handleKey(event.getKeyCode(), event.getRepeatCount())) {
                return true;
            }
        }
        return super.dispatchKeyEvent(event);
    }

    /**
     * 按键策略：
     * <ul>
     *   <li>菜单键：呼出/收起控制台</li>
     *   <li>控制台收起：OK 播放/暂停，← → 快退/快进 10s，↑ ↓ 呼出控制台</li>
     *   <li>控制台展开：方向键在按钮/进度条间移动焦点，OK 激活焦点项</li>
     *   <li>进度条聚焦时左右键快退/快进 10s，并立即刷新进度显示</li>
     * </ul>
     */
    private boolean handleKey(int keyCode, int repeatCount) {
        if (isMenuKey(keyCode)) {
            // 长按菜单键不重复切换显隐
            if (repeatCount == 0) {
                if (tvControlsVisible) {
                    hideTvControls();
                } else {
                    showTvControls(false);
                }
            }
            return true;
        }
        if (!tvControlsVisible) {
            return handleCollapsedKey(keyCode);
        }
        if (handleMediaKey(keyCode)) {
            return true;
        }
        View focus = getCurrentFocus();
        boolean focusInPanel = focus != null && tvControlPanel != null
                && isDescendant(tvControlPanel, focus);
        if (focusInPanel) {
            return handlePanelKey(keyCode, focus);
        }
        return handlePlayerAreaKey(keyCode);
    }

    /** 控制台收起时：OK 播放/暂停，左右进退，上下呼出控制台 */
    private boolean handleCollapsedKey(int keyCode) {
        switch (keyCode) {
            case KeyEvent.KEYCODE_DPAD_CENTER:
            case KeyEvent.KEYCODE_ENTER:
            case KeyEvent.KEYCODE_NUMPAD_ENTER:
            case KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE:
            case KeyEvent.KEYCODE_MEDIA_PLAY:
            case KeyEvent.KEYCODE_MEDIA_PAUSE:
                togglePlayPause();
                showTvControls(false);
                return true;
            case KeyEvent.KEYCODE_DPAD_LEFT:
            case KeyEvent.KEYCODE_MEDIA_REWIND:
                seekBy(-SEEK_STEP_MS);
                showTvControls(false);
                return true;
            case KeyEvent.KEYCODE_DPAD_RIGHT:
            case KeyEvent.KEYCODE_MEDIA_FAST_FORWARD:
                seekBy(SEEK_STEP_MS);
                showTvControls(false);
                return true;
            case KeyEvent.KEYCODE_DPAD_UP:
            case KeyEvent.KEYCODE_DPAD_DOWN:
                showTvControls(true);
                return true;
            default:
                return false;
        }
    }

    /** 控制台展开时：媒体键始终生效 */
    private boolean handleMediaKey(int keyCode) {
        switch (keyCode) {
            case KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE:
                togglePlayPause();
                showTvControls(false);
                return true;
            case KeyEvent.KEYCODE_MEDIA_REWIND:
                seekBy(-SEEK_STEP_MS);
                showTvControls(false);
                return true;
            case KeyEvent.KEYCODE_MEDIA_FAST_FORWARD:
                seekBy(SEEK_STEP_MS);
                showTvControls(false);
                return true;
            default:
                return false;
        }
    }

    /** 遥控器菜单键：部分机型为 KEYCODE_MENU，部分为 KEYCODE_TV_CONTENTS_MENU */
    private boolean isMenuKey(int keyCode) {
        return keyCode == KeyEvent.KEYCODE_MENU
                || keyCode == KeyEvent.KEYCODE_TV_CONTENTS_MENU;
    }

    /** 焦点在控制台内：进度条上左右调整进度，上下在按钮行与进度条之间切换 */
    private boolean handlePanelKey(int keyCode, View focus) {
        if (focus instanceof SeekBar) {
            // 进度条聚焦时自行处理左右键：native SeekBar 的按键调整会被
            // 定时刷新用播放器旧位置覆盖，导致进度回跳
            if (keyCode == KeyEvent.KEYCODE_DPAD_LEFT) {
                remoteSeekUntilMs = SystemClock.uptimeMillis() + REMOTE_SEEK_HOLD_MS;
                seekBy(-SEEK_STEP_MS);
                return true;
            }
            if (keyCode == KeyEvent.KEYCODE_DPAD_RIGHT) {
                remoteSeekUntilMs = SystemClock.uptimeMillis() + REMOTE_SEEK_HOLD_MS;
                seekBy(SEEK_STEP_MS);
                return true;
            }
        }
        if (keyCode == KeyEvent.KEYCODE_DPAD_UP) {
            if (!(focus instanceof SeekBar)) {
                tvSeekbar.requestFocus();
                return true;
            }
            return false;
        }
        if (keyCode == KeyEvent.KEYCODE_DPAD_DOWN) {
            if (focus instanceof SeekBar) {
                tvBtnPlayPause.requestFocus();
            } else {
                hideTvControls();
            }
            return true;
        }
        return false;
    }

    /** 焦点在播放画面上时，方向键与 OK 仍按全局快捷键处理 */
    private boolean handlePlayerAreaKey(int keyCode) {
        switch (keyCode) {
            case KeyEvent.KEYCODE_DPAD_CENTER:
            case KeyEvent.KEYCODE_ENTER:
            case KeyEvent.KEYCODE_NUMPAD_ENTER:
                togglePlayPause();
                showTvControls(false);
                return true;
            case KeyEvent.KEYCODE_DPAD_LEFT:
                seekBy(-SEEK_STEP_MS);
                showTvControls(false);
                return true;
            case KeyEvent.KEYCODE_DPAD_RIGHT:
                seekBy(SEEK_STEP_MS);
                showTvControls(false);
                return true;
            case KeyEvent.KEYCODE_DPAD_UP:
                showTvControls(true);
                return true;
            case KeyEvent.KEYCODE_DPAD_DOWN:
                hideTvControls();
                return true;
            default:
                return false;
        }
    }

    private boolean isDescendant(View root, View child) {
        View current = child;
        while (current != null) {
            if (current == root) {
                return true;
            }
            if (!(current.getParent() instanceof View)) {
                return false;
            }
            current = (View) current.getParent();
        }
        return false;
    }

    @Override
    protected void goBack() {
        // 控制台展开时返回键先收起控制台，再次按返回才退出
        if (tvControlsVisible) {
            hideTvControls();
            return;
        }
        super.goBack();
    }

    // ========================= 画面尺寸 / 生命周期 =========================

    /**
     * 按视频原始宽高比（含旋转元数据）约束 PlayerView 尺寸，居中显示。
     */
    private void applyVideoSizeFit() {
        if (player_view == null || lastVideoSize == null) {
            return;
        }
        VideoSize size = lastVideoSize;
        if (size.width <= 0 || size.height <= 0) {
            return;
        }
        View parent = (View) player_view.getParent();
        if (parent == null) {
            return;
        }
        int parentWidth = parent.getWidth();
        int parentHeight = parent.getHeight();
        if (parentWidth <= 0 || parentHeight <= 0) {
            parent.post(this::applyVideoSizeFit);
            return;
        }
        float ratio = (size.width * size.pixelWidthHeightRatio) / size.height;
        if (size.unappliedRotationDegrees == 90 || size.unappliedRotationDegrees == 270) {
            ratio = 1f / ratio;
        }
        if (ratio <= 0 || Float.isNaN(ratio) || Float.isInfinite(ratio)) {
            return;
        }
        int targetWidth;
        int targetHeight;
        if (parentWidth / (float) parentHeight > ratio) {
            targetHeight = parentHeight;
            targetWidth = Math.round(parentHeight * ratio);
        } else {
            targetWidth = parentWidth;
            targetHeight = Math.round(parentWidth / ratio);
        }
        ViewGroup.LayoutParams params = player_view.getLayoutParams();
        if (!(params instanceof FrameLayout.LayoutParams)) {
            return;
        }
        FrameLayout.LayoutParams layoutParams = (FrameLayout.LayoutParams) params;
        if (layoutParams.width == targetWidth && layoutParams.height == targetHeight
                && layoutParams.gravity == Gravity.CENTER) {
            return;
        }
        layoutParams.width = targetWidth;
        layoutParams.height = targetHeight;
        layoutParams.gravity = Gravity.CENTER;
        player_view.setLayoutParams(layoutParams);
    }

    @Override
    public void onConfigurationChanged(@NonNull Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        if (player_view != null) {
            player_view.post(this::applyVideoSizeFit);
        }
    }

    // ========================= 生命周期 =========================

    @Override
    protected void onResume() {
        super.onResume();
        // 接收模式由控制点决定播放状态，不强制恢复播放
        if (!receiverMode && player != null) {
            player.setPlayWhenReady(true);
        }
        showTvControls(false);
    }

    @Override
    protected void onPause() {
        super.onPause();
        mainHandler.removeCallbacks(progressRunnable);
        mainHandler.removeCallbacks(hideRunnable);
        mainHandler.removeCallbacks(seekRunnable);
        // 接收模式保持后台播放（音频继续），由控制点暂停
        if (!receiverMode && player != null) {
            player.pause();
        }
    }
}
