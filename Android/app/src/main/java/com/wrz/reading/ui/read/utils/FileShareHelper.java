package com.wrz.reading.ui.read.utils;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.webkit.MimeTypeMap;

import androidx.core.content.FileProvider;

import com.wrz.reading.R;

import java.io.File;
import java.util.ArrayList;
import java.util.List;

/**
 * 文件分享助手：通过 FileProvider 以 content:// URI 调起系统分享面板。从 FileUtils 拆分。
 * 由 FileUtils 门面委托调用，对外 API 保持不变。
 */
public final class FileShareHelper {
    private FileShareHelper() {}

    /**
     * 分享多个文件 或 单个文件
     * 通过 FileProvider 以 content:// URI 调起系统分享面板。
     * 单文件用 ACTION_SEND，多文件用 ACTION_SEND_MULTIPLE。
     */
    public static void shareFiles(Activity activity, List<File> files) {
        if (activity == null || files == null) return;
        ArrayList<Uri> uris = new ArrayList<>();
        for (File file : files) {
            uris.add(FileProvider.getUriForFile(activity,
                    activity.getPackageName() + ".fileprovider", file));
        }

        String mime = getMimeType(files.get(0).getName());
        Intent intent;
        if (uris.size() == 1) {
            intent = new Intent(Intent.ACTION_SEND);
            intent.setType(mime);
            intent.putExtra(Intent.EXTRA_STREAM, uris.get(0));
        } else {
            // 混合类型时统一用 */*，避免类型不匹配导致目标应用收不到
            boolean allSame = true;
            for (File file : files) {
                if (!getMimeType(file.getName()).equals(mime)) {
                    allSame = false;
                    break;
                }
            }
            intent = new Intent(Intent.ACTION_SEND_MULTIPLE);
            intent.setType(allSame ? mime : "*/*");
            intent.putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris);
        }
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        activity.startActivity(Intent.createChooser(intent, activity.getString(R.string.share)));
    }

    /**
     * 分享 单个文件
     * 通过 FileProvider 以 content:// URI 调起系统分享面板。
     * 单文件用 ACTION_SEND
     */
    public static void shareFile(Activity activity, File file) {
        if (activity == null || file == null) return;
        Uri uri = FileProvider.getUriForFile(activity,
                activity.getPackageName() + ".fileprovider", file);

        String mime = getMimeType(file.getName());
        Intent intent = new Intent(Intent.ACTION_SEND);
        intent.setType(mime);
        intent.putExtra(Intent.EXTRA_STREAM, uri);

        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        activity.startActivity(Intent.createChooser(intent, activity.getString(R.string.share)));
    }

    /**
     * 根据文件扩展名推断 MIME 类型，未知类型回退为通用二进制流。
     */
    private static String getMimeType(String fileName) {
        MimeTypeMap map = MimeTypeMap.getSingleton();
        String lower = fileName.toLowerCase();
        if (lower.endsWith(".wrz")) {
            return "application/zip";
        }
        if (lower.endsWith(".epub")) {
            return "application/epub+zip";
        }
        String ext = MimeTypeMap.getFileExtensionFromUrl(lower);
        String mime = ext != null ? map.getMimeTypeFromExtension(ext) : null;
        return mime != null ? mime : "application/octet-stream";
    }
}
