package dev.honorlineage.bypasscharge;

import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.BatteryManager;
import android.os.PowerManager;

import java.util.HashMap;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Thin Java adapter over the single-source Guest script /data/local/hlbin/hl_charge.
 * All hardware sysfs paths, thermal tables, and 4:1 HSC renegotiation logic live
 * strictly in runtime/hl_charge.sh (staged into /data/local/hlbin/hl_charge by prepare.sh).
 */
final class ChargeController {
    static final String PREFS_NAME = "charge_prefs";
    static final String KEY_SPEED_MODE = "speed_mode";
    static final String MODE_FAST = "FAST";
    static final String MODE_BALANCED = "BALANCED";
    static final String MODE_SLOW = "SLOW";

    private static final String HELPER = "/data/local/hlbin/hl_charge";

    private static final String PATH_ENABLE_CHARGER = "/sys/class/hw_power/interface/enable_charger";
    private static final String PATH_TURBO_ENABLE = "/sys/class/hw_power/interface/charge_turbo_enable";
    private static final String PATH_USB_ONLINE = "/sys/class/power_supply/usb/online";
    private static final String PATH_USB_UV = "/sys/class/power_supply/usb/voltage_now";
    private static final String PATH_USB_UA = "/sys/class/power_supply/usb/current_now";
    private static final String PATH_BATT_CAP = "/sys/class/power_supply/battery/capacity";
    private static final String PATH_BATT_TEMP = "/sys/class/power_supply/battery/temp";
    private static final String PATH_BATT_STATUS = "/sys/class/power_supply/battery/status";
    private static final String PATH_BATT_MA = "/sys/class/power_supply/battery/current_now";
    private static final String PATH_BATT_UV = "/sys/class/power_supply/battery/voltage_now";
    private static final String PATH_IBUS = "/sys/class/hw_power/interface/ibus";
    private static final String PATH_VBUS = "/sys/class/hw_power/interface/vbus";

    private static final Pattern P_FAST_VAL = Pattern.compile("\\b(?:hsc|sc|lvc)\\s+(\\d+)");
    private static final Pattern P_DCP_VAL = Pattern.compile("\\bdcp\\s+(\\d+)");

    static final class ChargeState {
        final boolean rootOk;
        final boolean bypassOn;
        final boolean usbOnline;
        final boolean powerSaveOn;
        final String speedMode;
        final int capacityPct;
        final double tempC;
        final String batteryStatus;
        final long battMa;
        final double watts;
        final double busVolts;
        final double busAmps;

        ChargeState(
                boolean rootOk,
                boolean bypassOn,
                boolean usbOnline,
                boolean powerSaveOn,
                String speedMode,
                int capacityPct,
                double tempC,
                String batteryStatus,
                long battMa,
                double watts,
                double busVolts,
                double busAmps) {
            this.rootOk = rootOk;
            this.bypassOn = bypassOn;
            this.usbOnline = usbOnline;
            this.powerSaveOn = powerSaveOn;
            this.speedMode = speedMode;
            this.capacityPct = capacityPct;
            this.tempC = tempC;
            this.batteryStatus = batteryStatus;
            this.battMa = battMa;
            this.watts = watts;
            this.busVolts = busVolts;
            this.busAmps = busAmps;
        }

        ChargeState withBypass(boolean on) {
            return new ChargeState(
                    rootOk, on, usbOnline, powerSaveOn, speedMode, capacityPct, tempC,
                    on ? "Discharging" : (usbOnline ? "Charging" : batteryStatus),
                    on ? 0L : battMa,
                    on ? 0.0 : watts,
                    busVolts, busAmps);
        }

        ChargeState withSpeedMode(String mode) {
            return new ChargeState(
                    rootOk, bypassOn, usbOnline, powerSaveOn, mode, capacityPct, tempC,
                    batteryStatus, battMa, watts, busVolts, busAmps);
        }

        ChargeState withPowerSave(boolean on) {
            return new ChargeState(
                    rootOk, bypassOn, usbOnline, on, speedMode, capacityPct, tempC,
                    batteryStatus, battMa, watts, busVolts, busAmps);
        }

        boolean isBatteryFull() {
            return usbOnline && !bypassOn && Math.abs(battMa) < 80L
                    && ("Full".equals(batteryStatus) || capacityPct >= 100);
        }

        boolean isActivelyCharging() {
            return usbOnline && !bypassOn && !isBatteryFull()
                    && watts >= 1.0 && ("Charging".equals(batteryStatus) || battMa >= 80L);
        }

        static ChargeState initial(Context ctx) {
            return new ChargeState(
                    true, false, false, isPowerSaveMode(ctx), getSavedMode(ctx),
                    -1, 0.0, "Unknown", 0L, 0.0, 0.0, 0.0);
        }
    }

    private ChargeController() {
    }

    static boolean isPowerSaveMode(Context ctx) {
        try {
            PowerManager pm = ctx.getSystemService(PowerManager.class);
            return pm != null && pm.isPowerSaveMode();
        } catch (Exception ignored) {
            return false;
        }
    }

    static String getSavedMode(Context ctx) {
        SharedPreferences sp = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE);
        String mode = sp.getString(KEY_SPEED_MODE, MODE_FAST);
        if (MODE_BALANCED.equals(mode) || MODE_SLOW.equals(mode)) {
            return mode;
        }
        return MODE_FAST;
    }

    static void saveMode(Context ctx, String mode) {
        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_SPEED_MODE, mode)
                .apply();
    }

    static String modeShortLabel(String mode) {
        if (MODE_SLOW.equals(mode)) return "Slow";
        if (MODE_BALANCED.equals(mode)) return "Balanced";
        return "Fast";
    }

    static ChargeState readState(Context ctx, RootShell shell) {
        RootShell.CmdResult res = shell.exec("sh " + HELPER + " telemetry");
        return parseState(ctx, res, null);
    }

    static ChargeState setBypass(Context ctx, RootShell shell, boolean enable) {
        String savedMode = getSavedMode(ctx);
        String cmd = "sh " + HELPER + " bypass " + (enable ? "on " : "off ") + savedMode + " --raw";
        RootShell.CmdResult res = shell.exec(cmd);
        if (res.exitCode == 2) {
            return readState(ctx, shell);
        }
        return parseState(ctx, res, null);
    }

    static ChargeState setSpeedMode(Context ctx, RootShell shell, String mode) {
        String normalized = normalizeMode(mode);
        saveMode(ctx, normalized);
        RootShell.CmdResult res = shell.exec("sh " + HELPER + " speed " + normalized + " --raw");
        return parseState(ctx, res, null);
    }

    static ChargeState setPowerSave(Context ctx, RootShell shell, boolean enable) {
        String cmd = "sh " + HELPER + " powersave " + (enable ? "on" : "off") + " --raw";
        RootShell.CmdResult res = shell.exec(cmd);
        return parseState(ctx, res, res.exitCode == 0 ? Boolean.valueOf(enable) : null);
    }

    private static String normalizeMode(String mode) {
        if (MODE_SLOW.equals(mode)) return MODE_SLOW;
        if (MODE_BALANCED.equals(mode)) return MODE_BALANCED;
        return MODE_FAST;
    }

    static ChargeState mergeStickyBattery(Context ctx, ChargeState base, Intent sticky) {
        boolean powerSave = isPowerSaveMode(ctx);
        if (sticky == null) {
            return base.powerSaveOn == powerSave ? base : base.withPowerSave(powerSave);
        }
        int plugged = sticky.getIntExtra(BatteryManager.EXTRA_PLUGGED, -1);
        boolean usbOnline = plugged > 0;
        int level = sticky.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
        int scale = sticky.getIntExtra(BatteryManager.EXTRA_SCALE, 100);
        int cap = (level >= 0 && scale > 0) ? Math.round((level * 100f) / scale) : base.capacityPct;
        int tempTenths = sticky.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Integer.MIN_VALUE);
        double tempC = tempTenths != Integer.MIN_VALUE ? (tempTenths / 10.0) : base.tempC;
        int st = sticky.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
        String statusStr = base.batteryStatus;
        if (st == BatteryManager.BATTERY_STATUS_CHARGING) statusStr = "Charging";
        else if (st == BatteryManager.BATTERY_STATUS_DISCHARGING) statusStr = "Discharging";
        else if (st == BatteryManager.BATTERY_STATUS_NOT_CHARGING) statusStr = "Not charging";
        else if (st == BatteryManager.BATTERY_STATUS_FULL) statusStr = "Full";

        return new ChargeState(
                base.rootOk,
                base.bypassOn,
                usbOnline,
                powerSave,
                base.speedMode,
                cap,
                tempC,
                statusStr,
                base.battMa,
                usbOnline ? base.watts : 0.0,
                usbOnline ? base.busVolts : 0.0,
                usbOnline ? base.busAmps : 0.0);
    }

    private static Map<String, String> parseHeadSections(String output) {
        Map<String, String> map = new HashMap<>();
        String currentKey = null;
        StringBuilder currentVal = new StringBuilder();
        String[] lines = output.split("\\r?\\n");
        for (String line : lines) {
            if (line.startsWith("==> ") && line.endsWith(" <==")) {
                if (currentKey != null) {
                    map.put(currentKey, currentVal.toString().trim());
                }
                currentKey = line.substring(4, line.length() - 4).trim();
                currentVal.setLength(0);
            } else if (currentKey != null) {
                if (currentVal.length() > 0) {
                    currentVal.append(' ');
                }
                currentVal.append(line.trim());
            }
        }
        if (currentKey != null) {
            map.put(currentKey, currentVal.toString().trim());
        }
        return map;
    }

    private static ChargeState parseState(
            Context ctx, RootShell.CmdResult res, Boolean powerSaveOverride) {
        String saved = getSavedMode(ctx);
        boolean powerSave = powerSaveOverride != null
                ? powerSaveOverride.booleanValue()
                : isPowerSaveMode(ctx);
        if (res.exitCode != 0 || res.output.isEmpty()) {
            return new ChargeState(
                    false, false, false, powerSave, saved, -1, 0.0, "Unknown", 0L, 0.0, 0.0, 0.0);
        }

        Map<String, String> sections = parseHeadSections(res.output);
        String en = sections.get(PATH_ENABLE_CHARGER);
        if (en == null || en.isEmpty()) {
            return new ChargeState(
                    false, false, false, powerSave, saved, -1, 0.0, "Unknown", 0L, 0.0, 0.0, 0.0);
        }
        String tb = sections.get(PATH_TURBO_ENABLE);
        boolean bypassOn = en.contains("dcp 0");
        boolean usbOnline = "1".equals(sections.get(PATH_USB_ONLINE));
        int cap = parseInt(sections.get(PATH_BATT_CAP), -1);
        double tempC = parseInt(sections.get(PATH_BATT_TEMP), 0) / 10.0;
        String status = sections.get(PATH_BATT_STATUS);
        if (status == null || status.isEmpty()) status = "Unknown";
        long battMa = parseLong(sections.get(PATH_BATT_MA), 0L);
        long battUv = parseLong(sections.get(PATH_BATT_UV), 0L);

        String mode = saved;
        if (!bypassOn) {
            if (en.contains("hsc 0") && en.contains("sc 0") && en.contains("lvc 0")) {
                mode = MODE_SLOW;
                saveMode(ctx, mode);
            } else if (en.contains("hsc 0") && en.contains("sc 1")) {
                mode = MODE_BALANCED;
                saveMode(ctx, mode);
            } else if (en.contains("hsc 1") && tb != null && tb.contains("dcp 1")) {
                mode = MODE_FAST;
                saveMode(ctx, mode);
            }
        }

        double busVolts = 0.0;
        double busAmps = 0.0;
        double watts = 0.0;
        String ibStr = sections.get(PATH_IBUS);
        String vbStr = sections.get(PATH_VBUS);
        if (ibStr != null && vbStr != null) {
            long ibMa = extractPositive(P_FAST_VAL, ibStr);
            long vbMv = extractPositive(P_FAST_VAL, vbStr);
            if (ibMa > 0 && vbMv > 0) {
                busAmps = ibMa / 1000.0;
                busVolts = vbMv / 1000.0;
                watts = (ibMa * (double) vbMv) / 1_000_000.0;
            }
        }
        if (usbOnline && (busVolts <= 0.5 || busAmps <= 0.01)) {
            long usbUv = parseLong(sections.get(PATH_USB_UV), 0L);
            long usbUa = Math.abs(parseLong(sections.get(PATH_USB_UA), 0L));
            long dcpIbMa = ibStr != null ? extractPositive(P_DCP_VAL, ibStr) : 0L;
            if (usbUv > 500_000L) {
                busVolts = usbUv / 1_000_000.0;
            }
            if (dcpIbMa > 0L) {
                busAmps = dcpIbMa / 1000.0;
            } else if (usbUa > 0L) {
                busAmps = usbUa / 1_000_000.0;
            }
            if (watts <= 0.0 && !bypassOn && busVolts > 0.5 && busAmps > 0.01) {
                watts = busVolts * busAmps;
            }
        }
        if (watts <= 0.0 && usbOnline && !bypassOn && battUv > 0 && battMa != 0) {
            watts = (Math.abs(battMa) * (double) battUv) / 1_000_000_000.0;
        }

        return new ChargeState(
                true, bypassOn, usbOnline, powerSave, mode, cap, tempC, status,
                battMa, watts, busVolts, busAmps);
    }

    private static long extractPositive(Pattern p, String text) {
        Matcher m = p.matcher(text);
        while (m.find()) {
            try {
                long v = Long.parseLong(m.group(1));
                if (v > 0) {
                    return v;
                }
            } catch (NumberFormatException ignored) {
            }
        }
        return 0L;
    }

    private static int parseInt(String s, int fallback) {
        if (s == null) return fallback;
        try {
            return Integer.parseInt(s.trim());
        } catch (NumberFormatException ignored) {
            return fallback;
        }
    }

    private static long parseLong(String s, long fallback) {
        if (s == null) return fallback;
        try {
            return Long.parseLong(s.trim());
        } catch (NumberFormatException ignored) {
            return fallback;
        }
    }
}
