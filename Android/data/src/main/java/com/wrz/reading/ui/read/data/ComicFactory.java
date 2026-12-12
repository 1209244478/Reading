package com.wrz.reading.ui.read.data;

import com.wrz.reading.ui.read.model.Comic;
import com.wrz.reading.ui.read.model.FileType;
import com.wrz.reading.ui.read.model.ReadItem;
import com.wrz.reading.ui.read.utils.FileUtils;
import com.wrz.reading.ui.read.utils.VideoUtils;

import java.io.File;
import java.util.List;

/**
 * 漫画对象工厂：根据文件（目录/压缩包/视频/音乐）构建 Comic。
 * 从 Comic model 迁移至此——这是依赖文件工具的创建逻辑，不应属于纯数据模型。
 */
public final class ComicFactory {
    private ComicFactory() {}

    /**
     * 根据文件类型构建 Comic 对象。
     * 支持图片目录、zip、pdf、epub。
     */
    public static Comic buildComicFromFile(File file) {
        String name = file.getName();
        String ext = FileUtils.isSupportedExtFormat(name);

        if (file.isDirectory()) {
            // 文件夹：统计图片+视频作为漫画内容
            List<ReadItem> media = FileUtils.getMediaFilesRecursive(file);
            if (media.isEmpty()) return null;
            File cover = FileUtils.getFirstImageFile(file);
            String coverPath = cover != null ? cover.getAbsolutePath() : "";
            return Comic.uncompressed(name, file.getAbsolutePath(), coverPath, media.size(), "image");
        }

        if (FileUtils.SPECIAL_FORMATS.equals(ext)) {
            return Comic.uncompressed(name, file.getAbsolutePath(), "", 0, FileType.ZIP.getCode());
        }
        if (FileUtils.PDF_FORMATS.equals(ext)) {
            return Comic.uncompressed(name, file.getAbsolutePath(), "", 0, FileType.PDF.getCode());
        }
        if (FileUtils.EPUB_FORMATS.equals(ext)) {
            return Comic.uncompressed(name, file.getAbsolutePath(), "", 0, FileType.EPUB.getCode());
        }
        // 视频文件：交由播放器打开
        if (FileUtils.isVideoFile(name)) {
            // 生成非首帧缩略图作为封面，避免纯黑封面
            String cover = VideoUtils.generateThumbnailFile(file, name);
            return Comic.uncompressed(name, file.getAbsolutePath(), cover, 1, FileType.VIDEO.getCode());
        }
        // 音乐文件：交由播放器打开
        if (FileUtils.isMusicFile(name)) {
            return Comic.uncompressed(name, file.getAbsolutePath(), "", 1, FileType.MUSIC.getCode());
        }
        return null;
    }

}
