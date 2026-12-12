package com.wrz.reading.ui.read.data;

import com.wrz.reading.ui.read.model.Comic;
import com.wrz.reading.ui.read.utils.FileUtils;
import com.wrz.reading.ui.read.utils.ZipUtils;

import java.io.File;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 漫画体积计算器：统计漫画文件本体大小与解压缓存大小。
 * 每个解压目录仅做一趟递归遍历；计算涉及磁盘 IO，应在后台线程执行。
 */
public final class ComicSizeCalculator {

    /**
     * 进程内缓存：缓存目录绝对路径 -> (目录最后修改时间, 目录大小)。
     * 目录未变化时跳过递归遍历，避免每次进入合集页都重扫全库缓存目录（列表/开书卡顿主因之一）。
     * 解压/清理后目录 lastModified 会变化，自动重算，保证结果正确。
     * 用访问顺序 LRU，上限 200 项，防止无限增长。
     */
    private static final int CACHE_LIMIT = 200;
    private static final Map<String, long[]> SIZE_CACHE =
            new LinkedHashMap<String, long[]>(CACHE_LIMIT, 0.75f, true) {
                @Override
                protected boolean removeEldestEntry(Map.Entry<String, long[]> eldest) {
                    return size() > CACHE_LIMIT;
                }
            };

    private ComicSizeCalculator() {
    }

    /**
     * 统计列表中所有漫画的体积，并把每个漫画的缓存大小写入其 cacheSize 字段；
     * 同时预计算文件本体大小（fileSize）与目录标志（isDirectory），
     * 供列表绑定与排序使用，避免主线程做磁盘 stat。
     *
     * @param comics 待统计的漫画列表
     * @return [0] 解压缓存总大小；[1] 文件本体总大小
     */
    public static long[] calculate(List<Comic> comics) {
        final long[] totalSize = {0, 0};
        for (Comic comic : comics) {
            File file = new File(comic.getPath());
            boolean isDir = file.isDirectory();
            comic.setDirectory(isDir);
            long fileLength = 0;
            if (file.exists()) {
                fileLength = file.length();
                totalSize[1] += fileLength;
            }
            comic.setFileSize(fileLength);

            long size = folderSizeCached(comic.getPath());
            totalSize[0] += size;

            comic.setCacheSize(size);
        }
        return totalSize;
    }

    /**
     * 带缓存的缓存目录体积统计。目录的 lastModified 未变化时直接复用上次结果，
     * 跳过昂贵的递归遍历。目录不存在时返回 0；目录重建后 mtime 变化会自动重算。
     */
    private static synchronized long folderSizeCached(String comicPath) {
        File tempExtractDir = ZipUtils.getTempExtractDir(comicPath);
        if (tempExtractDir == null || !tempExtractDir.isDirectory()) {
            return 0L;
        }
        String key = tempExtractDir.getAbsolutePath();
        long modified = tempExtractDir.lastModified();
        long[] cached = SIZE_CACHE.get(key);
        // 修改时间相同或都读到 0（部分文件系统不更新目录 mtime）时复用缓存
        if (cached != null && cached[0] == modified) {
            return cached[1];
        }
        long size = FileUtils.getFolderSize(key);
        SIZE_CACHE.put(key, new long[]{modified, size});
        return size;
    }
}
