package com.wrz.reading.app;

import android.content.Context;

import com.wrz.reading.common.PrefManager;
import com.wrz.reading.ui.read.data.ComicDatabase;
import com.wrz.reading.ui.wheel.data.Template;
import com.wrz.reading.ui.wheel.data.WheelDatabase;
import com.wrz.reading.ui.wheel.data.WheelRepository;

/**
 * 应用级服务容器：集中持有全 App 共享的单例服务，取代原先散落在
 * MyApplication 中的 public static 字段。
 *
 * 职责：仅做服务的注册与只读访问，不含业务逻辑。
 * 初始化由 MyApplication.onCreate() 调用 init() 完成。
 */
public final class AppServices {

    private static volatile AppServices INSTANCE;

    private final Context appContext;
    private final ComicDatabase comicDatabase;
    private final WheelDatabase wheelDatabase;
    private final WheelRepository wheelRepository;
    private final PrefManager prefManager;
    private final Template template;
    private final boolean tablet;

    private AppServices(MyApplication app) {
        this.appContext = app.getApplicationContext();
        this.comicDatabase = ComicDatabase.getInstance(app);
        this.wheelDatabase = WheelDatabase.getInstance(app);
        this.wheelRepository = WheelRepository.getInstance();
        this.prefManager = PrefManager.getInstance(app);
        this.template = new Template();
        this.tablet = app.getResources().getBoolean(com.wrz.reading.R.bool.is_table);
    }

    /** 获取全局唯一容器（MyApplication.onCreate 中完成初始化）*/
    public static AppServices get() {
        if (INSTANCE == null) {
            throw new IllegalStateException("AppServices 尚未初始化，请在 Application.onCreate 中调用 init()");
        }
        return INSTANCE;
    }

    static void init(MyApplication app) {
        if (INSTANCE == null) {
            synchronized (AppServices.class) {
                if (INSTANCE == null) {
                    INSTANCE = new AppServices(app);
                }
            }
        }
    }

    // ---- 原 MyApplication 静态字段的只读访问器 ----
    public Context context() { return appContext; }
    public ComicDatabase comicDatabase() { return comicDatabase; }
    public WheelDatabase wheelDatabase() { return wheelDatabase; }
    public WheelRepository wheelRepository() { return wheelRepository; }
    public PrefManager manager() { return prefManager; }
    public Template template() { return template; }
    public boolean isTablet() { return tablet; }
    public Context app() { return appContext; }
}
