package com.hihonor.chr;

public final class HnChrReportConnImpl {
    private static final HnChrReportConnImpl INSTANCE = new HnChrReportConnImpl();

    private HnChrReportConnImpl() {}

    public static HnChrReportConnImpl getInstance() {
        return INSTANCE;
    }

    public void handleChrLogItemFlow(int a, int b, int c, String d) {
        // No-op telemetry stub.
    }
}
