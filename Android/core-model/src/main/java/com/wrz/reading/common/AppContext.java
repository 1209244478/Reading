package com.wrz.reading.common;

import android.content.Context;

/**
 * 全局应用 Context 提供者（仅持有 Context 引用，无业务逻辑）。
 * 由 Application.onCreate 初始化，供各层获取 application context，
 * 避免数据层/领域层依赖 app 模块的 MyApplication 类型。
 */
public final class AppContext {

    private static volatile Context INSTANCE;

    private AppContext() {}

    /** 由 Application.onCreate 调用，仅设置一次 */
    public static void init(Context context) {
        if (INSTANCE == null) {
            INSTANCE = context.getApplicationContext();
        }
    }

    /** 获取 application context */
    public static Context get() {
        if (INSTANCE == null) {
            throw new IllegalStateException("AppContext 尚未初始化，请在 Application.onCreate 中调用 init()");
        }
        return INSTANCE;
    }
}
