package com.wrz.reading.ui.read.activity;

import android.content.Context;
import android.content.Intent;
import android.util.Log;
import android.view.View;
import android.widget.TextView;
import android.widget.Toast;

import androidx.annotation.OptIn;
import androidx.media3.common.Tracks;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.ui.PlayerView;

import com.wrz.reading.featureread.R;
import com.wrz.reading.ui.read.data.VideoDownloadManager;
import com.wrz.reading.ui.read.model.DownloadTask;

/**
 * 投屏接收播放页（手机/平板）。
 * 播放 DLNA / WrzCast 控制点推送的地址，并响应发送端的播放/暂停/seek/换片指令。
 * 仅保留接收端必要能力：标题、下载、音轨切换、播放器自带控制条。
 * 不涉及 Comic 进度存储/恢复、播放列表与自动连播。
 */
@OptIn(markerClass = UnstableApi.class)
public class ReceiverVideoPlayerActivity extends BaseVideoActivity
        implements GestureHandler.GestureHost {

    static final String TAG = "ReceiverVideoPlayer";

    /** 以接收端模式启动（DLNA/WrzCast 控制点推送视频） */
    public static boolean RenderStart(Context context,
                                      String uri, String title, String casterName) {
        Intent intent = new Intent(context, ReceiverVideoPlayerActivity.class);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        intent.putExtra(EXTRA_STREAM_URI, uri);
        intent.putExtra(EXTRA_TITLE, title);
        intent.putExtra(EXTRA_CASTER_NAME, casterName);
        try {
            context.startActivity(intent);
            return true;
        } catch (Exception e) {
            Log.w(TAG, "启动投屏接收页失败", e);
        }
        return false;
    }

    private TextView tv_name;
    private View player_top_bar;
    private View audio_track_button;
    private TextView gesture_indicator;

    /** 双击/长按/滑动 seek、亮度/音量手势 */
    private final GestureHandler gestureHandler = new GestureHandler(this, this, mainHandler);

    /** 当前媒体是否存在多条可播音轨 */
    private boolean audioSelectable;

    @Override
    public int getLayoutId() {
        return R.layout.activity_receiver_video_player;
    }

    @Override
    protected void onIntentParsed() {
        if (streamUri == null || streamUri.isEmpty()) {
            finish();
        }
    }

    @Override
    public void initView() {
        player_view = findViewById(R.id.player_view);
        tv_name = findViewById(R.id.tv_name);
        player_top_bar = findViewById(R.id.player_top_bar);
        audio_track_button = findViewById(R.id.audio_track_button);
        gesture_indicator = findViewById(R.id.gesture_indicator);

        setClick(audio_track_button, v -> showPlayerAudioTrackDialog());
        setClick(R.id.download_button, v -> startDownload());
        // 顶部标题栏跟随播放器控制条显隐
        player_view.setControllerVisibilityListener(
                (PlayerView.ControllerVisibilityListener) visibility ->
                        player_top_bar.setVisibility(visibility));
    }

    @Override
    public void initData() {
        // 接收播放所需数据在 getIntentData / configView 中初始化
    }

    @Override
    public void configView() {
        // 先确认投屏请求，接受后才开始播放
        if (!receiverConfirmHandled) {
            receiverConfirmHandled = true;
            final String caster = getIntentCasterName();
            showIncomingCastDialog(caster, videoTitle, this::startPlayback);
            return;
        }
        startPlayback();
    }

    private void startPlayback() {
        initPlayer();
        tv_name.setText(videoTitle);
        player_view.showController();
        // 与本地播放页一致：单击切控制条、双击快进/退、滑动 seek/亮度/音量
        gestureHandler.setupGestures();
    }

    // ========================= GestureHandler.GestureHost =========================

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
    public boolean isControlsLocked() {
        // 接收页无锁定功能
        return false;
    }

    @Override
    protected void onMediaTitleChanged(String title) {
        if (tv_name != null) {
            tv_name.setText(title);
        }
    }

    @Override
    protected void onTracksChanged(Tracks tracks) {
        audioSelectable = countSelectableAudioTracks(tracks) > 1;
        syncAudioTrackVisibility();
    }

    private void syncAudioTrackVisibility() {
        if (audio_track_button != null) {
            audio_track_button.setVisibility(audioSelectable ? View.VISIBLE : View.GONE);
        }
    }

    @Override
    public void goBack() {
        // 控制条展开时先收起，再次返回才退出
        if (player_view != null && player_view.isControllerFullyVisible()) {
            player_view.hideController();
            return;
        }
        super.goBack();
    }

    @Override
    protected void onDestroy() {
        gestureHandler.removeHintCallback();
        super.onDestroy();
    }

    /**
     * 把当前接收中的视频加入下载列表（支持暂停/恢复/断点续传）。
     */
    private void startDownload() {
        final String url = streamUri;
        if (url == null || !url.startsWith("http")) {
            Toast.makeText(this, getString(R.string.msg_download_no_source), Toast.LENGTH_SHORT).show();
            return;
        }
        VideoDownloadManager.getInstance().enqueue(url, videoTitle, (result, task) -> {
            if (isFinishing() || isDestroyed()) {
                return;
            }
            int msgRes;
            if (result == VideoDownloadManager.ENQUEUE_ADDED) {
                msgRes = R.string.msg_download_added;
            } else if (result == VideoDownloadManager.ENQUEUE_EXISTS) {
                if (task != null && task.getStatus() == DownloadTask.STATUS_COMPLETED) {
                    msgRes = R.string.msg_download_completed;
                } else if (task != null && (task.getStatus() == DownloadTask.STATUS_DOWNLOADING
                        || task.getStatus() == DownloadTask.STATUS_PENDING)) {
                    msgRes = R.string.msg_download_in_progress;
                } else {
                    msgRes = R.string.msg_download_exists;
                }
            } else {
                msgRes = R.string.msg_download_failed_retry;
            }
            Toast.makeText(this, getString(msgRes), Toast.LENGTH_SHORT).show();
        });
    }
}
