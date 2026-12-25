package com.android.internal.telephony;

public final class HwTelephonyFactory {
    private static final HwChrServiceManager CHR_NOOP = new HwChrServiceManager() {
        @Override
        public void reportCallException(String appName, int subId, int callType, String params) {}
    };
    private static final HwVolteChrManager VOLTE_CHR_NOOP = new HwVolteChrManager() {
        @Override
        public void setRemoteCauseCode(int causeCode) {}
    };

    private HwTelephonyFactory() {}

    public static HwChrServiceManager getHwChrServiceManager() {
        return CHR_NOOP;
    }

    public static HwVolteChrManager getHwVolteChrManager() {
        return VOLTE_CHR_NOOP;
    }
}
