package com.wrz.reading.common;

import android.content.Context;

/**
 * 动态资源访问Helper：通过资源名在运行时查找 color/string。
 * 供 library 模块（如 :data）访问定义在主 App 中的资源——
 * library 无法在编译期引用 app 的 R 类，动态查找是标准解法。
 */
public final class AppRes {

    private AppRes() {}

    /** 按名称获取颜色资源 ID；找不到时返回 0 */
    public static int color(String name) {
        Context ctx = AppContext.get();
        int id = ctx.getResources().getIdentifier(name, "color", ctx.getPackageName());
        return id != 0 ? id : 0;
    }

    /** 按名称获取颜色值；找不到时返回 0（minSdk 23，Resources.getColor(int) 可用） */
    @SuppressWarnings("deprecation")
    public static int getColor(String name) {
        int id = color(name);
        return id != 0 ? AppContext.get().getResources().getColor(id) : 0;
    }

    /** 按名称获取字符串；找不到时返回空串 */
    public static String string(String name) {
        Context ctx = AppContext.get();
        int id = ctx.getResources().getIdentifier(name, "string", ctx.getPackageName());
        return id != 0 ? ctx.getString(id) : "";
    }

    /** 按名称获取 bool；找不到时返回 false */
    public static boolean booleanValue(String name) {
        Context ctx = AppContext.get();
        int id = ctx.getResources().getIdentifier(name, "bool", ctx.getPackageName());
        return id != 0 && ctx.getResources().getBoolean(id);
    }
}
