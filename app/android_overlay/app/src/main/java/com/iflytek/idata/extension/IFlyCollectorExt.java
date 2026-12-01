package com.iflytek.idata.extension;

import android.content.Context;

/**
 * libmsc.so 在 JNI_OnLoad 时会 FindClass 这个类，缺少它会导致加载失败。
 * 这里只提供它需要的方法形状，不做任何数据采集。
 */
public class IFlyCollectorExt {

    private static IFlyCollectorExt instance;

    private final Context context;
    private String first;
    private String second;

    private IFlyCollectorExt(Context context) {
        this.context = context;
    }

    public static IFlyCollectorExt a(Context context) {
        if (instance == null) {
            synchronized (IFlyCollectorExt.class) {
                if (instance == null) {
                    instance = new IFlyCollectorExt(context);
                }
            }
        }
        return instance;
    }

    private native Class<?> getClass(Context context, String a, String b);

    public String d() {
        return first;
    }

    public String e() {
        return second;
    }

    public void a(String value) {
        if (value != null && value.length() > 0) first = value;
    }

    public void b(String value) {
        if (value != null && value.length() > 0) second = value;
    }

    String a() {
        return "-1";
    }

    byte[] f() {
        return null;
    }

    String b() {
        if (context == null) return null;
        return context.getFilesDir().getAbsolutePath() + "/iflytek/idata/cache/";
    }

    void c() {
    }
}
