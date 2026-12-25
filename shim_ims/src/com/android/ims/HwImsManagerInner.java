package com.android.ims;

import android.content.Context;

public final class HwImsManagerInner {
    private HwImsManagerInner() {}

    public static boolean isDualImsAvailable() {
        return true;
    }

    public static void updateImsServiceConfig(Context context, int phoneId, boolean force) {
        // No-op on AOSP LineageOS 23.2; ImsResolver manages MmTelFeature config.
    }
}
