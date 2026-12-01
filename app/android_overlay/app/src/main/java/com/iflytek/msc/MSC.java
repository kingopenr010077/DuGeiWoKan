package com.iflytek.msc;

/**
 * libmsc.so 的 Java 绑定。
 * 方法名必须与 so 内 Java_com_iflytek_msc_MSC_* 导出符号逐一对应，
 * 参数签名（byte[] / char[] / MSCSessionInfo）也必须一致。
 */
public class MSC {

    static {
        System.loadLibrary("msc");
    }

    public static native int DebugLog(boolean enabled);

    public static native int QMSPLogin(byte[] a, byte[] b, byte[] params);

    public static native int QMSPLogOut();

    public static native int QTTSInit(byte[] params);

    public static native char[] QTTSSessionBegin(byte[] params, MSCSessionInfo info);

    public static native int QTTSTextPut(char[] sessionId, byte[] text);

    public static native byte[] QTTSAudioGet(char[] sessionId, MSCSessionInfo info);

    public static native int QTTSGetParam(char[] sessionId, byte[] key, MSCSessionInfo info);

    public static native char[] QTTSAudioInfo(char[] sessionId);

    public static native int QTTSSessionEnd(char[] sessionId, byte[] reason);

    public static native int QTTSFini();
}
