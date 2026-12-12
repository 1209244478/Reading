package com.wrz.reading.common;
import com.wrz.reading.app.AppServices;

import android.content.pm.ApplicationInfo;

import com.wrz.reading.app.MyApplication;

public class LogUtil {
    private static volatile Logable mLog;

    /**
     * release 包关闭 v/d/i/w 日志：这些调用遍布各生命周期与绑定热路径，
     * 字符串拼接 + 系统日志写入会累积成可观开销。e/wtf 始终保留以便线上排错。
     * 用 ApplicationInfo.debuggable 判断，避免依赖 BuildConfig 生成（AGP 8 默认不生成）。
     */
    private static final boolean VERBOSE_ENABLED = isDebuggable();

    private static boolean isDebuggable() {
        try {
            if (AppServices.get().app() == null) return true; // 未初始化时保守开启，不影响调试
            ApplicationInfo info = AppServices.get().app().getApplicationInfo();
            return (info.flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0;
        } catch (Throwable t) {
            return true;
        }
    }

    public static Logable getLogable() {
        if (mLog == null) {
            synchronized (Logable.class) {
                if (mLog == null) {
                    mLog = new LogImpl();
                }
            }
        }
        return mLog;
    }

    public static void v(String str, String str2) {
        if (VERBOSE_ENABLED) getLogable().v(str, str2);
    }

    public static void v(String str, String str2, Throwable th) {
        if (VERBOSE_ENABLED) getLogable().v(str, str2, th);
    }

    public static void d(String str, String str2) {
        if (VERBOSE_ENABLED) getLogable().d(str, str2);
    }

    public static void d(String str, String str2, Throwable th) {
        if (VERBOSE_ENABLED) getLogable().d(str, str2, th);
    }

    public static void i(String str, String str2) {
        if (VERBOSE_ENABLED) getLogable().i(str, str2);
    }

    public static void i(String str, String str2, Throwable th) {
        if (VERBOSE_ENABLED) getLogable().i(str, str2, th);
    }

    public static void e(String str, String str2) {
        getLogable().e(str, str2);
    }

    public static void e(String str, String str2, Throwable th) {
        getLogable().e(str, str2, th);
    }

    public static void w(String str, Throwable th) {
        if (VERBOSE_ENABLED) getLogable().w(str, th);
    }

    public static void w(String str, String str2) {
        if (VERBOSE_ENABLED) getLogable().w(str, str2);
    }

    public static void wtf(String str, String str2) {
        getLogable().wtf(str, str2);
    }

    public static void wtf(String str, Throwable th) {
        getLogable().wtf(str, th);
    }

    public static void wtf(String str, String str2, Throwable th) {
        getLogable().wtf(str, str2, th);
    }

    public static void close() {
        getLogable().close();
        mLog = null;
    }
}