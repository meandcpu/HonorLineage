package com.hihonor.hncollie;

import android.os.Bundle;

public final class HnCollieServiceManager {
    private static final HnCollieServiceManager INSTANCE = new HnCollieServiceManager();

    private HnCollieServiceManager() {}

    public static HnCollieServiceManager getInstance() {
        return INSTANCE;
    }

    public int reportHnCollieData(String tag, int code, Bundle data) {
        return 0;
    }
}
