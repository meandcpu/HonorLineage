package com.hihonor.android.telephony;

import android.telephony.SubscriptionManager;

public final class HwTelephonyManager {
    private static final HwTelephonyManager INSTANCE = new HwTelephonyManager();

    private HwTelephonyManager() {}

    public static HwTelephonyManager getDefault() {
        return INSTANCE;
    }

    public int getDefault4GSlotId() {
        try {
            int subId = SubscriptionManager.getDefaultDataSubscriptionId();
            int slot = SubscriptionManager.getSlotIndex(subId);
            if (slot >= 0) {
                return slot;
            }
        } catch (Throwable ignored) {
        }
        return 0;
    }
}
