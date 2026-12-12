package com.wrz.reading.ui.read.activity;

import android.net.Uri;
import android.os.Handler;
import android.os.Looper;

import androidx.annotation.OptIn;
import androidx.appcompat.app.AlertDialog;
import androidx.media3.common.C;
import androidx.media3.common.Format;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MediaMetadata;
import androidx.media3.common.Player;
import androidx.media3.common.TrackSelectionOverride;
import androidx.media3.common.TrackSelectionParameters;
import androidx.media3.common.Tracks;
import androidx.media3.common.VideoSize;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.datasource.FileDataSource;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.source.MediaSource;
import androidx.media3.exoplayer.source.ProgressiveMediaSource;
import androidx.media3.ui.PlayerView;

import com.wrz.reading.featureread.R;
import com.wrz.reading.common.BaseActivity;
import com.wrz.reading.ui.read.dlna.DlnaRendererManager;
import com.wrz.reading.ui.read.wrzcast.WrzCastReceiverManager;

import java.io.File;
import java.util.ArrayList;
import java.util.List;

/**
 * 视频播放页基类。
 *
 * 统一三类播放页的公共能力：
 * <ul>
 *   <li>ExoPlayer / PlayerView 生命周期与基础播放控制（播放暂停、seek、时长/位置）</li>
 *   <li>本地文件与接收端推流两种媒体源</li>
 *   <li>播放器音轨选择</li>
 *   <li>接收端模式：DLNA / WrzCast 播放桥、推流地址切换、进度缓存</li>
 * </ul>
 *
 * 子类负责页面布局、控件绑定以及各自的交互：
 * {@link VideoPlayerActivity}（手机本地播放 + 投屏发送）、
 * {@link ReceiverVideoPlayerActivity}（投屏接收页）、
 * {@link TvVideoPlayerActivity}（电视遥控器播放页）。
 */
@OptIn(markerClass = UnstableApi.class)
public abstract class BaseVideoActivity extends BaseActivity {

    public static final String EXTRA_VIDEO_PATH = "video_path";
    public static final String EXTRA_TITLE = "title";
    /** 接收端推流地址（沿用历史 key，保持 Intent 兼容） */
    public static final String EXTRA_STREAM_URI = "cast_uri";
    public static final String EXTRA_CASTER_NAME = "cast_name";
    /** 接收模式标记（沿用历史 key，保持 Intent 兼容） */
    public static final String EXTRA_RECEIVER_MODE = "receiver_mode";

    /** 接收端进度缓存刷新间隔 */
    private static final long RECEIVER_PROGRESS_INTERVAL_MS = 500L;

    protected ExoPlayer player;
    protected PlayerView player_view;

    /** 统一主线程 Handler：接收端进度刷新 / 子类定时任务共用 */
    protected final Handler mainHandler = new Handler(Looper.getMainLooper());

    protected String videoPath;
    protected String videoTitle;
    /** 接收端推流地址，非空即接收模式 */
    protected String streamUri;
    protected boolean receiverMode;
    /** 接收端：seek 早于 prepare 完成时缓存，STATE_READY 后执行 */
    protected long pendingSeekMs;
    /** 接收端：供控制点线程查询的进度/时长缓存 */
    protected volatile long receiverPositionMs;
    protected volatile long receiverDurationMs;
    /** 接收端：投屏请求确认是否已处理 */
    protected boolean receiverConfirmHandled;

    private DlnaRendererManager.PlayerBridge playerBridge;
    private final Runnable receiverUpdateRunnable = this::updateReceiverPosition;

    // ========================= 会话与媒体源 =========================

    @Override
    public void getIntentData() {
        videoPath = getIntent().getStringExtra(EXTRA_VIDEO_PATH);
        streamUri = getIntent().getStringExtra(EXTRA_STREAM_URI);
        receiverMode = streamUri != null;
        videoTitle = getIntent().getStringExtra(EXTRA_TITLE);
        if (videoTitle == null || videoTitle.isEmpty()) {
            videoTitle = videoPath != null
                    ? new File(videoPath).getName()
                    : getString(R.string.title_cast_receive);
        }
        onIntentParsed();
    }

    /** 子类补充解析各自 Intent 字段 */
    protected void onIntentParsed() {
    }

    /**
     * 创建 ExoPlayer 并按当前模式准备媒体。调用前子类需先绑定 {@link #player_view}。
     */
    protected void initPlayer() {
        player = new ExoPlayer.Builder(this).build();
        player_view.setPlayer(player);
        player.addListener(new Player.Listener() {
            @Override
            public void onIsPlayingChanged(boolean isPlaying) {
                if (receiverMode) {
                    DlnaRendererManager.getInstance().onReceiverPlayStateChanged(isPlaying);
                    WrzCastReceiverManager.getInstance().onReceiverPlayStateChanged(isPlaying);
                }
                BaseVideoActivity.this.onIsPlayingChanged(isPlaying);
            }

            @Override
            public void onPlaybackStateChanged(int playbackState) {
                // 接收端：准备好后执行缓存的 seek
                if (receiverMode && playbackState == Player.STATE_READY && pendingSeekMs > 0) {
                    player.seekTo(pendingSeekMs);
                    pendingSeekMs = 0;
                }
                BaseVideoActivity.this.onPlaybackStateChanged(playbackState);
            }

            @Override
            public void onTracksChanged(Tracks tracks) {
                BaseVideoActivity.this.onTracksChanged(tracks);
            }

            @Override
            public void onVideoSizeChanged(VideoSize videoSize) {
                BaseVideoActivity.this.onVideoSizeChanged(videoSize);
            }
        });

        if (receiverMode) {
            player.setMediaItem(createStreamMediaItem(streamUri, videoTitle));
        } else {
            player.setMediaSource(createLocalMediaSource(videoPath));
        }
        player.prepare();
        player.setPlayWhenReady(true);
    }

    /** 本地文件播放源：FileDataSource 直读，无缓存 */
    protected MediaSource createLocalMediaSource(String path) {
        return new ProgressiveMediaSource.Factory(FileDataSource::new)
                .createMediaSource(MediaItem.fromUri(Uri.fromFile(new File(path))));
    }

    /** 接收端推流媒体 */
    protected MediaItem createStreamMediaItem(String uri, String title) {
        return new MediaItem.Builder()
                .setUri(uri)
                .setMediaMetadata(new MediaMetadata.Builder().setTitle(title).build())
                .build();
    }

    /** 切换媒体源并立即播放 */
    protected void playLocalMedia(MediaSource source) {
        if (player == null) {
            return;
        }
        player.setMediaSource(source);
        player.prepare();
        player.setPlayWhenReady(true);
    }

    /** 切换媒体并立即播放（接收端换片） */
    protected void playMediaItem(MediaItem item) {
        if (player == null) {
            return;
        }
        player.setMediaItem(item);
        player.prepare();
        player.setPlayWhenReady(true);
    }

    /** 切换到本地文件：更新路径/标题并重播音轨选择 */
    protected void playLocalFile(String path, String title) {
        videoPath = path;
        videoTitle = title;
        clearAudioOverride();
        playLocalMedia(createLocalMediaSource(path));
        onMediaTitleChanged(title);
    }

    /** 接收端切换推流地址 */
    protected void playNewCast(String uri, String title) {
        streamUri = uri;
        videoTitle = title;
        clearAudioOverride();
        playMediaItem(createStreamMediaItem(uri, title));
        onMediaTitleChanged(title);
    }

    /** 媒体标题变化（子类更新标题控件） */
    protected void onMediaTitleChanged(String title) {
    }

    // ========================= 基础播放控制 =========================

    protected void togglePlayPause() {
        if (player == null) {
            return;
        }
        if (player.isPlaying()) {
            player.pause();
        } else {
            player.setPlayWhenReady(true);
        }
    }

    /** 跳到指定位置（自动按媒体时长裁剪） */
    protected void seekTo(long targetMs) {
        if (player == null) {
            return;
        }
        long duration = durationMs();
        long target = Math.max(0, targetMs);
        if (duration > 0) {
            target = Math.min(target, duration);
        }
        player.seekTo(target);
        onSeekApplied(target, duration);
    }

    /** 相对当前位置快进/快退 */
    protected void seekBy(long deltaMs) {
        if (player == null) {
            return;
        }
        seekTo(positionMs() + deltaMs);
    }

    protected long durationMs() {
        if (player == null) {
            return 0;
        }
        long duration = player.getDuration();
        return duration == C.TIME_UNSET || duration < 0 ? 0 : duration;
    }

    protected long positionMs() {
        return player != null ? Math.max(0, player.getCurrentPosition()) : 0;
    }

    /** seek 已提交（子类可立即按目标位置刷新进度 UI） */
    protected void onSeekApplied(long positionMs, long durationMs) {
    }

    // ========================= 播放器回调 =========================

    protected void onIsPlayingChanged(boolean isPlaying) {
    }

    protected void onPlaybackStateChanged(int playbackState) {
    }

    protected void onTracksChanged(Tracks tracks) {
    }

    protected void onVideoSizeChanged(VideoSize videoSize) {
    }

    // ========================= 音轨选择 =========================

    /** 统计可播放的音频轨道数 */
    protected static int countSelectableAudioTracks(Tracks tracks) {
        if (tracks == null) {
            return 0;
        }
        int count = 0;
        for (Tracks.Group group : tracks.getGroups()) {
            if (group.getType() != C.TRACK_TYPE_AUDIO) {
                continue;
            }
            for (int i = 0; i < group.length; i++) {
                if (group.isTrackSupported(i)) {
                    count++;
                }
            }
        }
        return count;
    }

    /** 切换视频时清掉上一部视频的音轨强制选择，恢复自动选轨 */
    protected void clearAudioOverride() {
        if (player == null) {
            return;
        }
        player.setTrackSelectionParameters(
                player.getTrackSelectionParameters().buildUpon()
                        .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                        .build());
    }

    /**
     * 列出播放器音轨供选择（TrackSelectionOverride 即时生效）。
     * 只有多音轨时才弹窗。
     */
    protected void showPlayerAudioTrackDialog() {
        if (player == null) {
            return;
        }
        Tracks tracks = player.getCurrentTracks();
        List<String> labels = new ArrayList<>();
        List<TrackSelectionOverride> overrides = new ArrayList<>();
        labels.add(getString(R.string.audio_track_auto));
        overrides.add(null);
        int checked = 0;
        int seq = 0;
        for (Tracks.Group group : tracks.getGroups()) {
            if (group.getType() != C.TRACK_TYPE_AUDIO) {
                continue;
            }
            for (int i = 0; i < group.length; i++) {
                if (!group.isTrackSupported(i)) {
                    continue;
                }
                seq++;
                Format format = group.getTrackFormat(i);
                String label;
                if (format.label != null && !format.label.isEmpty()) {
                    label = format.label;
                } else if (format.language != null && !format.language.isEmpty()) {
                    label = getString(R.string.audio_track_with_lang, seq, format.language);
                } else {
                    label = getString(R.string.audio_track_number, seq);
                }
                labels.add(label);
                overrides.add(new TrackSelectionOverride(group.getMediaTrackGroup(), i));
                if (group.isTrackSelected(i)) {
                    checked = labels.size() - 1;
                }
            }
        }
        if (labels.size() <= 2) {
            // 自动 + 单音轨：无需选择
            return;
        }
        new AlertDialog.Builder(this)
                .setTitle(getString(R.string.title_select_audio_track))
                .setSingleChoiceItems(labels.toArray(new String[0]), checked, (dialog, which) -> {
                    dialog.dismiss();
                    TrackSelectionParameters.Builder pb =
                            player.getTrackSelectionParameters().buildUpon();
                    pb.clearOverridesOfType(C.TRACK_TYPE_AUDIO);
                    TrackSelectionOverride override = overrides.get(which);
                    if (override != null) {
                        pb.addOverride(override);
                    }
                    player.setTrackSelectionParameters(pb.build());
                })
                .setNegativeButton(getString(R.string.btn_cancel), null)
                .show();
    }

    // ========================= 接收端桥接 =========================

    @Override
    protected void onStart() {
        super.onStart();
        if (receiverMode) {
            registerReceiverBridge();
        }
    }

    @Override
    protected void onStop() {
        super.onStop();
        if (receiverMode) {
            mainHandler.removeCallbacks(receiverUpdateRunnable);
        }
    }

    /**
     * 注册 DLNA / WrzCast 播放桥：接收端页面的播放/暂停/seek/换片由控制点经此驱动。
     */
    protected void registerReceiverBridge() {
        if (playerBridge == null) {
            playerBridge = new DlnaRendererManager.PlayerBridge() {
                @Override
                public void play() {
                    if (player != null) {
                        player.setPlayWhenReady(true);
                    }
                }

                @Override
                public void pause() {
                    if (player != null) {
                        player.setPlayWhenReady(false);
                    }
                }

                @Override
                public void stop() {
                    if (player != null) {
                        player.stop();
                    }
                    finish();
                }

                @Override
                public void seekTo(long ms) {
                    // 推流刚 SetURI+Play 后可能仍在 BUFFERING，此时 seek 会被忽略
                    if (player == null || player.getPlaybackState() != Player.STATE_READY) {
                        pendingSeekMs = ms;
                    } else {
                        player.seekTo(ms);
                    }
                }

                @Override
                public void setUri(String uri, String title, boolean isNewDevice, String casterName) {
                    if (uri == null) {
                        return;
                    }
                    if (isNewDevice) {
                        showIncomingCastDialog(casterName == null ? "" : casterName, title,
                                () -> acceptNewCast(uri, title, casterName));
                    } else {
                        acceptNewCast(uri, title, casterName);
                    }
                }

                @Override
                public long getPositionMs() {
                    return receiverPositionMs;
                }

                @Override
                public long getDurationMs() {
                    return receiverDurationMs;
                }
            };
        }
        DlnaRendererManager.getInstance().registerBridge(playerBridge);
        WrzCastReceiverManager.getInstance().registerBridge(playerBridge);
        // 同步当前传输状态：若控制点在 Activity 启动前已发 Pause，则保持暂停
        String dlnaState = DlnaRendererManager.getInstance().getTransportState();
        String wrzState = WrzCastReceiverManager.getInstance().getTransportState();
        if (player != null
                && ("PAUSED_PLAYBACK".equals(dlnaState) || "PAUSED_PLAYBACK".equals(wrzState))) {
            player.setPlayWhenReady(false);
        }
        mainHandler.removeCallbacks(receiverUpdateRunnable);
        mainHandler.post(receiverUpdateRunnable);
    }

    protected void acceptNewCast(String uri, String title, String casterName) {
        DlnaRendererManager.getInstance().setCurrentCasterName(casterName);
        WrzCastReceiverManager.getInstance().setCurrentCasterName(casterName);
        playNewCast(uri, title);
    }

    /**
     * 投屏请求确认框：接受后执行 onAccept，拒绝则停止接收并退出。
     */
    protected void showIncomingCastDialog(String casterName, String title, Runnable onAccept) {
        new AlertDialog.Builder(this)
                .setTitle(getString(R.string.title_cast_request))
                .setMessage(getString(R.string.msg_cast_incoming, casterName, title))
                .setPositiveButton(getString(R.string.accept), (d, w) -> onAccept.run())
                .setNegativeButton(getString(R.string.refuse), (d, w) -> {
                    DlnaRendererManager.getInstance().onStop();
                    WrzCastReceiverManager.getInstance().onStop();
                    finish();
                })
                .setCancelable(false)
                .show();
    }

    protected String getIntentCasterName() {
        String caster = getIntent().getStringExtra(EXTRA_CASTER_NAME);
        return caster == null ? "" : caster;
    }

    /**
     * 主线程定期把播放进度写入缓存，供 DLNA/WrzCast 控制点线程查询。
     */
    private void updateReceiverPosition() {
        if (player == null) {
            mainHandler.postDelayed(receiverUpdateRunnable, RECEIVER_PROGRESS_INTERVAL_MS);
            return;
        }
        receiverPositionMs = player.getCurrentPosition();
        long duration = player.getDuration();
        // 未就绪时 getDuration 返回 C.TIME_UNSET，需当作 0，避免返回非法时长
        receiverDurationMs = duration == C.TIME_UNSET ? 0 : duration;
        mainHandler.postDelayed(receiverUpdateRunnable, RECEIVER_PROGRESS_INTERVAL_MS);
    }

    // ========================= 释放 =========================

    @Override
    protected void onDestroy() {
        super.onDestroy();
        mainHandler.removeCallbacks(receiverUpdateRunnable);
        if (receiverMode) {
            DlnaRendererManager.getInstance().onPlayerDestroyed();
            WrzCastReceiverManager.getInstance().onPlayerDestroyed();
        }
        if (player != null) {
            player.release();
            player = null;
        }
    }

    /**
     * 播放器有自定义手势/遥控器交互，默认关闭全局按压缩放反馈
     */
    @Override
    protected boolean isPressFeedbackEnabled() {
        return false;
    }
}
