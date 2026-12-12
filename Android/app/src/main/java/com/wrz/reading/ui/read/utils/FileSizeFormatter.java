package com.wrz.reading.ui.read.utils;

import java.text.DecimalFormat;

/**
 * 文件大小格式化：将字节数格式化为可读字符串。从 FileUtils 拆分。
 * 由 FileUtils 门面委托调用，对外 API 保持不变。
 */
public final class FileSizeFormatter {
    private FileSizeFormatter() {}

    /**
     * 转换文件大小
     *
     * @param fileLen 单位B
     * @return
     */
    public static String formatFileSizeToString(long fileLen) {
        DecimalFormat df = new DecimalFormat("0.00");
        String fileSizeString = "";
        if (fileLen < 1024) {
            fileSizeString = df.format((double) fileLen) + "B";
        } else if (fileLen < 1048576) {
            fileSizeString = df.format((double) fileLen / 1024) + "K";
        } else if (fileLen < 1073741824) {
            fileSizeString = df.format((double) fileLen / 1048576) + "M";
        } else {
            fileSizeString = df.format((double) fileLen / 1073741824) + "G";
        }
        return fileSizeString;
    }
}
