package com.iflytek.msc;

/**
 * 会话状态结构体。
 * 字段名由 libmsc.so 通过 GetFieldID 查找，必须逐字匹配（包括 epstatues 的拼写）。
 */
public class MSCSessionInfo {

    public byte[] buffer = null;
    public int epstatues = 0;
    public int errorcode = 0;
    public int buflen = -1;
    public int sesstatus = -1;
    public int rsltstatus = 2;
}
