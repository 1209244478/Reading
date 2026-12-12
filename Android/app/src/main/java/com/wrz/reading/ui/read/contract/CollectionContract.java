package com.wrz.reading.ui.read.contract;

/**
 * 书架/合集模块的共享契约常量。
 * 原存放于已删除的 CollectionFragment 中，由书架页与合集详情页共用。
 */
public final class CollectionContract {
    /** 未分组集合的特殊 ID */
    public static final long UNCATEGORIZED_ID = -1L;
    /** 全部集合的特殊 ID */
    public static final long ALL_ID = -2L;
    /** Bundle 参数：集合 ID */
    public static final String ARG_COLLECTION_ID = "collectionId";
    /** Bundle 参数：集合名称 */
    public static final String ARG_COLLECTION_NAME = "collectionName";

    private CollectionContract() {}
}
