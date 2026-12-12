package com.wrz.reading.ui.read.utils;

import com.wrz.reading.common.LogUtil;
import com.wrz.reading.common.Constant;

import java.io.BufferedReader;
import java.io.FileInputStream;
import java.io.InputStreamReader;
import java.io.IOException;

/**
 * EPUB 路径解析器：解析 EPUB 解压目录中的 OPF 路径。从 FileUtils 拆分。
 * 由 FileUtils 门面委托调用，对外 API 保持不变。
 */
public final class EpubPathResolver {
    private static final String TAG = "EpubPathResolver";

    private EpubPathResolver() {}

    public static String getEpubFolderPath(String epubFileName) {
        return Constant.getPathEpub() + "/" + epubFileName;
    }

    /**
     * 从 EPUB 的 META-INF/container.xml 中解析 OPF 的 full-path 属性值。
     * 失败或不存在时返回空字符串。
     */
    private static String parseOpfPath(String unzipDir) {
        String opfPath = "";
        try (BufferedReader br = new BufferedReader(new InputStreamReader(new FileInputStream(unzipDir
                + "/META-INF/container.xml"), "UTF-8"))) {
            String line;
            while ((line = br.readLine()) != null) {
                if (line.contains("full-path")) {
                    int start = line.indexOf("full-path");
                    int start2 = line.indexOf('\"', start);
                    int stop2 = line.indexOf('\"', start2 + 1);
                    if (start2 > -1 && stop2 > start2) {
                        opfPath = line.substring(start2 + 1, stop2).trim();
                        break;
                    }
                }
            }
        } catch (NullPointerException | IOException e) {
            LogUtil.e(TAG, e.toString());
        }
        return opfPath;
    }

    public static String getPathOPF(String unzipDir) {
        String mPathOPF = parseOpfPath(unzipDir);
        if (!mPathOPF.contains("/")) {
            return null;
        }
        int last = mPathOPF.lastIndexOf('/');
        if (last > -1) {
            mPathOPF = mPathOPF.substring(0, last);
        }
        return mPathOPF;
    }

    public static boolean checkOPFInRootDirectory(String unzipDir) {
        String mPathOPF = parseOpfPath(unzipDir);
        return !mPathOPF.contains("/");
    }
}
