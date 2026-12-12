package com.wrz.reading.ui.read.model;

import com.chad.library.adapter.base.entity.MultiItemEntity;

import java.io.File;
import java.util.Locale;

/**
 * 阅读器内单个媒体文件的包装：图片/视频/音乐按扩展名归类为 multi-item 类型。
 */
public class ReadItem implements MultiItemEntity {

    private File file;

    public final static int TYPE_IMAGE = 0;

    public final static int TYPE_VIDEO = 1;

    public final static int TYPE_MUSIC = 2;

    public ReadItem(File file) {
        this.file = file;
    }

    public File getFile() {
        return file;
    }

    public void setFile(File file) {
        this.file = file;
    }

    // 扩展名集合与 FileUtils 的 SUPPORTED_* 保持一致；内联于此使 model 层不再依赖 utils 层
    private static final String[] IMG_EXT = {".jpg", ".jpeg", ".png", ".gif", ".webp"};
    private static final String[] VIDEO_EXT = {".mp4", ".mkv", ".avi", ".mov", ".flv", ".ts", ".webm", ".3gp", ".m4v", ".wmv", ".rmvb", ".rm"};

    @Override
    public int getItemType() {
        String lower = file.getName().toLowerCase(Locale.ROOT);
        for (String ext : IMG_EXT) {
            if (lower.endsWith(ext)) return TYPE_IMAGE;
        }
        for (String ext : VIDEO_EXT) {
            if (lower.endsWith(ext)) return TYPE_VIDEO;
        }
        return TYPE_MUSIC;
    }
}
