package com.android.internal.telephony;

public interface HwChrServiceManager {
    void reportCallException(String appName, int subId, int callType, String params);
}
