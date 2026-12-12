package com.wrz.reading.common

import android.content.Context
import android.os.Environment

/**
 * 应用路径提供者：集中计算缓存根目录与存储可用性。
 * 从 ui.read.utils.FileUtils 下沉到 common 层，供各功能模块共用，
 * 避免 common 反向依赖 read（拆 module 的前置解环）。
 */
object PathProvider {

    /** 外置存储是否可写 */
    @JvmStatic
    fun isSdCardAvailable(): Boolean =
        Environment.MEDIA_MOUNTED == Environment.getExternalStorageState()

    /**
     * 获取应用缓存根目录：
     * 外置存储可用时用 /sdcard/Android/data/<包名>/cache，
     * 否则用 /data/data/<包名>/cache。
     */
    @JvmStatic
    fun createRootPath(context: Context): String =
        if (isSdCardAvailable()) {
            context.externalCacheDir?.path ?: context.cacheDir.path
        } else {
            context.cacheDir.path
        }
}
