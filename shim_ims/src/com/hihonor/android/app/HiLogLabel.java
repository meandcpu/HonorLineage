package com.hihonor.android.app;

public final class HiLogLabel {
    public final int type;
    public final int domain;
    public final String tag;

    public HiLogLabel(int type, int domain, String tag) {
        this.type = type;
        this.domain = domain;
        this.tag = tag;
    }
}
