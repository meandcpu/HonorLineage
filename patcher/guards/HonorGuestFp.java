package com.android.server.locksettings;

import android.os.IBinder;
import android.util.Log;

import java.io.File;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.lang.reflect.Method;
import java.util.Arrays;

/**
 * Honor 400 (DNY-NX9) isolated Guest fingerprint & optical UDFPS LHBM bridge.
 *
 * Uses throwaway Gatekeeper/Fingerprint user id 90 (/data/vendor_de/90/fpdata) so Host MagicOS
 * User 0 (/data/misc/gatekeeper/100000, /data/vendor_de/0/fpdata) is NEVER read or modified.
 *
 * Validated in Stage 1 on Honor 400:
 *   - QSEE Gatekeeper enroll/verifyChallenge(uid=90) yields a real 69-byte TEE-signed HAT.
 *   - Honor HTEE fingerprint@2.1 setActiveGroup(90, "/data/vendor_de/90/fpdata") returns 0.
 *   - Honor HTEE enroll(hat69, 90, timeout) accepts QSEE's UID 90 HAT and enters STATE_ENROLL.
 *   - IExtBiometricsFingerprint@2.2 sendCmdToHal(52/62) drives LHBM capture & light-spot exit.
 *
 * Every public method catches Throwable and never throws into system_server.
 * Inactive unless /data/system/oneos_guest_fp_own exists.
 */
public final class HonorGuestFp implements Runnable {
    public static final int GUEST_UID = 90;
    public static final String GUEST_FP_DIR = "/data/vendor_de/90/fpdata";

    private static final String TAG = "HonorGuestFp";
    private static final String FLAG = "oneos_guest_fp_own";
    private static final String HANDLE_FILE = "oneos_guest_fp_handle";
    private static final String GK_SERVICE = "android.service.gatekeeper.IGateKeeperService";

    private static final String EXT_IFACE_21 =
            "vendor.honor.hardware.biometrics.fingerprint@2.1::IExtBiometricsFingerprint";
    private static final String EXT_IFACE_22 =
            "vendor.honor.hardware.biometrics.fingerprint@2.2::IExtBiometricsFingerprint";
    private static final int EXT_TX_SEND_CMD_TO_HAL = 20;
    private static final int CMD_LHBM_CAPTURE = 52;
    private static final int CMD_LIGHT_SPOT_EXIT = 62;

    private static final String TP_IFACE_10 =
            "vendor.honor.hardware.tp@1.0::ITouchscreen";
    private static final int TP_TX_SET_FEATURE_CONFIG = 39; // 0x27
    private static final int TP_FEATURE_FP_SWITCH = 2;
    private static final String TP_SYSFS_FALLBACK =
            "/sys/touchscreen/fingerprint_switch_ctrl";
    private static final String FP_DEV = "/dev/fingerprint";
    private static final int FP_IOC_CMD_ENABLE_IRQ = 0x6601;
    private static final int FP_IOC_CMD_DISABLE_IRQ = 0x6602;
    private static final String POWER_SERVICE = "power";
    private static final int ACQUIRED_GOOD = 0;
    private static final int ACQUIRED_VENDOR = 6;
    private static final int VENDOR_SCREEN_OFF_FINGER_DOWN = 1105;
    private static final int VENDOR_LHBM_OFF = 1106;
    private static final int VENDOR_FINGER_UP = 1103;
    private static final int WAKE_REASON_BIOMETRIC = 17;
    private static final int DISPLAY_STATE_OFF = 1;
    private static final int DISPLAY_STATE_DOZE = 3;
    private static final long SCREEN_OFF_UNMUTE_TIMEOUT_MS = 1500L;

    private static final File sDir = new File("/data/system");
    private static final Object sScreenOffLock = new Object();

    private static volatile boolean sChecked;
    private static volatile boolean sOn;
    private static byte[] sHandle;
    private static byte[] sPin;
    private static Object sExtFp;
    private static Object sTp;
    private static boolean sScreenOffTpMuted;
    private static boolean sScreenOffDozeActive;
    private static int sScreenOffMuteGen;

    private final int mTimeoutGen;

    private HonorGuestFp(int timeoutGen) {
        mTimeoutGen = timeoutGen;
    }

    @Override
    public void run() {
        try {
            Thread.sleep(SCREEN_OFF_UNMUTE_TIMEOUT_MS);
        } catch (InterruptedException ignored) {
            // proceed to cleanup check
        }
        finishScreenOffCapture(mTimeoutGen, "timeout", true);
    }

    public static boolean on() {
        if (!sChecked) {
            try {
                sOn = new File(sDir, FLAG).exists();
            } catch (Throwable t) {
                sOn = false;
            }
            sChecked = true;
        }
        return sOn;
    }

    public static int mapUser(int user) {
        try {
            if (on() && user == 0) {
                return GUEST_UID;
            }
        } catch (Throwable t) {
            // fall through
        }
        return user;
    }

    public static String mapStorePath(int gid, String path) {
        try {
            if (on() && (gid == 0 || gid == GUEST_UID)) {
                return GUEST_FP_DIR;
            }
        } catch (Throwable t) {
            // fall through
        }
        return path;
    }

    public static synchronized void onPinVerified(byte[] credential) {
        if (!on() || credential == null || credential.length == 0) {
            return;
        }
        try {
            byte[] previous = sPin;
            sPin = credential.clone();
            if (sHandle == null) {
                sHandle = readHandle();
            }
            if (sHandle == null) {
                sHandle = gkEnroll(null, null, credential);
                if (sHandle != null) {
                    writeHandle(sHandle);
                }
                Log.i(TAG, "onPinVerified: uid " + GUEST_UID + " enrolled=" + (sHandle != null));
            } else if (!gkVerifies(sHandle, credential)) {
                if (previous != null && !Arrays.equals(previous, credential) && gkVerifies(sHandle, previous)) {
                    byte[] kept = gkEnroll(sHandle, previous, credential);
                    Arrays.fill(previous, (byte) 0);
                    if (kept != null) {
                        sHandle = kept;
                        writeHandle(kept);
                        Log.i(TAG, "onPinVerified: uid " + GUEST_UID + " re-enrolled keeping SID");
                        return;
                    }
                }
                gkClear();
                sHandle = gkEnroll(null, null, credential);
                if (sHandle != null) {
                    writeHandle(sHandle);
                }
                Log.i(TAG, "onPinVerified: uid " + GUEST_UID + " reset & enrolled=" + (sHandle != null));
            }
        } catch (Throwable t) {
            Log.w(TAG, "onPinVerified failed", t);
        }
    }

    public static synchronized byte[] hatForChallenge(long challenge) {
        if (!on() || sHandle == null || sPin == null) {
            Log.w(TAG, "hatForChallenge: not ready (on=" + on()
                    + ", handle=" + (sHandle != null) + ", pin=" + (sPin != null) + ")");
            return null;
        }
        try {
            Object gk = getGkService();
            if (gk == null) {
                return null;
            }
            Method m = gk.getClass().getMethod("verifyChallenge",
                    int.class, long.class, byte[].class, byte[].class);
            Object resp = m.invoke(gk, GUEST_UID, challenge, sHandle, sPin);
            byte[] hat = payloadIfOk(resp, "verifyChallenge");
            Log.i(TAG, "hatForChallenge: challenge=" + (challenge != 0L)
                    + ", hatLen=" + (hat == null ? -1 : hat.length));
            return (hat != null && hat.length == 69) ? hat : null;
        } catch (Throwable t) {
            Log.w(TAG, "hatForChallenge failed", t);
            return null;
        }
    }

    public static synchronized void wipe() {
        try {
            gkClear();
        } catch (Throwable t) {
            // ignore
        }
        try {
            sHandle = null;
            if (sPin != null) {
                Arrays.fill(sPin, (byte) 0);
                sPin = null;
            }
            new File(sDir, HANDLE_FILE).delete();
        } catch (Throwable t) {
            // ignore
        }
    }

    public static void onFingerDown() {
        if (!on()) {
            return;
        }
        sendExtCmd(CMD_LHBM_CAPTURE);
    }

    public static void onFingerUp() {
        if (!on()) {
            return;
        }
        sendExtCmd(CMD_LIGHT_SPOT_EXIT);
    }

    public static void setTpFpMode(boolean enable) {
        if (!on()) {
            return;
        }
        sendTpFpConfig(enable ? "1,1" : "1,0");
        if (!enable) {
            finishScreenOffCapture(-1, "setTpFpMode(false)", false);
        }
    }

    public static void onAcquired(int acquiredInfo, int vendorCode) {
        if (!on()) {
            return;
        }
        try {
            if (acquiredInfo == ACQUIRED_GOOD) {
                finishScreenOffCapture(-1, "acquired(0)", false);
                return;
            }
            if (acquiredInfo != ACQUIRED_VENDOR) {
                return;
            }
            if (vendorCode == VENDOR_SCREEN_OFF_FINGER_DOWN) {
                if (!isPowerInteractive()) {
                    boolean muted;
                    int gen;
                    synchronized (sScreenOffLock) {
                        muted = fpIoctl(FP_IOC_CMD_DISABLE_IRQ);
                        sScreenOffTpMuted = muted;
                        gen = ++sScreenOffMuteGen;
                    }
                    boolean dozeOk = setDozeDisplayOverride(DISPLAY_STATE_DOZE, 0, 0.0f);
                    if (dozeOk) {
                        synchronized (sScreenOffLock) {
                            if (sScreenOffMuteGen == gen) {
                                sScreenOffDozeActive = true;
                            }
                        }
                        Log.i(TAG, "onAcquired(1105): muted tp_irq=" + muted + " & entered black DOZE");
                    } else {
                        Object pm = getPowerService();
                        if (pm != null) {
                            long now = (Long) Class.forName("android.os.SystemClock")
                                    .getMethod("uptimeMillis").invoke(null);
                            pm.getClass().getMethod("wakeUp",
                                    long.class, int.class, String.class, String.class)
                                    .invoke(pm, now, WAKE_REASON_BIOMETRIC,
                                            "HonorGuestFp:screenOffUdfps", "android");
                        }
                        Log.i(TAG, "onAcquired(1105): muted tp_irq=" + muted + " & fallback wakeUp");
                    }
                    if (muted || dozeOk) {
                        Thread t = new Thread(new HonorGuestFp(gen), "HonorGuestFp-Unmute");
                        t.setDaemon(true);
                        t.start();
                    }
                }
            } else if (vendorCode == VENDOR_LHBM_OFF || vendorCode == VENDOR_FINGER_UP) {
                finishScreenOffCapture(-1, "acquired(6," + vendorCode + ")", true);
            }
        } catch (Throwable t) {
            Log.w(TAG, "onAcquired(" + acquiredInfo + "," + vendorCode + ") failed", t);
        }
    }

    private static void finishScreenOffCapture(int expectedGen, String reason, boolean restoreDozeOff) {
        boolean needUnmute;
        boolean needDozeOff;
        synchronized (sScreenOffLock) {
            if (expectedGen >= 0 && sScreenOffMuteGen != expectedGen) {
                return;
            }
            needUnmute = sScreenOffTpMuted;
            needDozeOff = restoreDozeOff && sScreenOffDozeActive;
            if (!needUnmute && !needDozeOff) {
                return;
            }
            if (needUnmute) {
                sScreenOffTpMuted = false;
            }
            if (needDozeOff) {
                sScreenOffDozeActive = false;
            }
        }
        try {
            if (needUnmute) {
                boolean ok = fpIoctl(FP_IOC_CMD_ENABLE_IRQ);
                Log.i(TAG, "unmuteScreenOffTp(" + reason + ") ok=" + ok);
            }
            if (needDozeOff && !isPowerInteractive()) {
                boolean offOk = setDozeDisplayOverride(DISPLAY_STATE_OFF, 0, Float.NaN);
                Log.i(TAG, "restoreDozeOff(" + reason + ") ok=" + offOk);
            }
        } catch (Throwable t) {
            Log.w(TAG, "finishScreenOffCapture(" + reason + ") failed", t);
        }
    }

    private static boolean setDozeDisplayOverride(int state, int reason, float brightness) {
        try {
            Class<?> ls = Class.forName("com.android.server.LocalServices");
            Class<?> pmiCls = Class.forName("android.os.PowerManagerInternal");
            Object pmi = ls.getMethod("getService", Class.class).invoke(null, pmiCls);
            if (pmi == null) {
                Log.w(TAG, "setDozeDisplayOverride: PowerManagerInternal unavailable");
                return false;
            }
            pmiCls.getMethod("setDozeOverrideFromDreamManager",
                    int.class, int.class, float.class, boolean.class)
                    .invoke(pmi, state, reason, brightness, false);
            return true;
        } catch (Throwable t) {
            Log.w(TAG, "setDozeDisplayOverride(" + state + ") failed", t);
            return false;
        }
    }

    private static boolean isPowerInteractive() {
        try {
            Object pm = getPowerService();
            if (pm == null) {
                return true;
            }
            return (Boolean) pm.getClass().getMethod("isInteractive").invoke(pm);
        } catch (Throwable t) {
            Log.w(TAG, "isPowerInteractive failed", t);
            return true;
        }
    }

    private static boolean fpIoctl(int cmd) {
        try (FileInputStream in = new FileInputStream(FP_DEV)) {
            FileDescriptor fd = in.getFD();
            Class.forName("android.system.Os")
                    .getMethod("ioctlInt", FileDescriptor.class, int.class)
                    .invoke(null, fd, cmd);
            return true;
        } catch (Throwable t) {
            Log.w(TAG, "fpIoctl(0x" + Integer.toHexString(cmd) + ") failed", t);
            return false;
        }
    }

    // ---- Gatekeeper helpers via IGateKeeperService$Stub.asInterface ----

    private static Object getGkService() throws Throwable {
        Class<?> sm = Class.forName("android.os.ServiceManager");
        IBinder b = (IBinder) sm.getMethod("getService", String.class).invoke(null, GK_SERVICE);
        if (b == null) {
            Log.w(TAG, "no " + GK_SERVICE);
            return null;
        }
        Class<?> stub = Class.forName("android.service.gatekeeper.IGateKeeperService$Stub");
        return stub.getMethod("asInterface", IBinder.class).invoke(null, b);
    }

    private static byte[] payloadIfOk(Object resp, String op) throws Throwable {
        if (resp == null) {
            Log.w(TAG, op + ": null response");
            return null;
        }
        int rc = (Integer) resp.getClass().getMethod("getResponseCode").invoke(resp);
        if (rc != 0) {
            Log.w(TAG, op + ": rc=" + rc);
            return null;
        }
        return (byte[]) resp.getClass().getMethod("getPayload").invoke(resp);
    }

    private static byte[] gkEnroll(byte[] curHandle, byte[] curPin, byte[] newPin) throws Throwable {
        Object gk = getGkService();
        if (gk == null) {
            return null;
        }
        Method m = gk.getClass().getMethod("enroll",
                int.class, byte[].class, byte[].class, byte[].class);
        Object resp = m.invoke(gk, GUEST_UID, curHandle, curPin, newPin);
        return payloadIfOk(resp, "enroll");
    }

    private static boolean gkVerifies(byte[] handle, byte[] pin) throws Throwable {
        Object gk = getGkService();
        if (gk == null) {
            return false;
        }
        Method m = gk.getClass().getMethod("verify", int.class, byte[].class, byte[].class);
        Object resp = m.invoke(gk, GUEST_UID, handle, pin);
        return payloadIfOk(resp, "verify") != null;
    }

    private static void gkClear() throws Throwable {
        Object gk = getGkService();
        if (gk == null) {
            return;
        }
        gk.getClass().getMethod("clearSecureUserId", int.class).invoke(gk, GUEST_UID);
    }

    // ---- Honor optical UDFPS IExtBiometricsFingerprint@2.2 sendCmdToHal ----

    private static synchronized void sendExtCmd(int cmdId) {
        try {
            if (sExtFp == null) {
                sExtFp = Class.forName("android.os.HwBinder")
                        .getMethod("getService", String.class, String.class)
                        .invoke(null, EXT_IFACE_22, "default");
            }
            if (sExtFp == null) {
                return;
            }
            transactSendCmd(sExtFp, cmdId);
        } catch (Throwable t) {
            sExtFp = null;
            try {
                Object retry = Class.forName("android.os.HwBinder")
                        .getMethod("getService", String.class, String.class)
                        .invoke(null, EXT_IFACE_22, "default");
                if (retry != null) {
                    sExtFp = retry;
                    transactSendCmd(retry, cmdId);
                }
            } catch (Throwable t2) {
                Log.w(TAG, "sendCmdToHal(" + cmdId + ") failed", t2);
            }
        }
    }

    private static void transactSendCmd(Object binder, int cmdId) throws Throwable {
        Class<?> ihb = Class.forName("android.os.IHwBinder");
        Class<?> hwp = Class.forName("android.os.HwParcel");
        Object req = hwp.getConstructor().newInstance();
        Object rep = hwp.getConstructor().newInstance();
        try {
            hwp.getMethod("writeInterfaceToken", String.class).invoke(req, EXT_IFACE_21);
            hwp.getMethod("writeInt32", int.class).invoke(req, cmdId);
            ihb.getMethod("transact", int.class, hwp, hwp, int.class)
                    .invoke(binder, EXT_TX_SEND_CMD_TO_HAL, req, rep, 0);
            hwp.getMethod("verifySuccess").invoke(rep);
            hwp.getMethod("releaseTemporaryStorage").invoke(req);
            int ret = (Integer) hwp.getMethod("readInt32").invoke(rep);
            Log.i(TAG, "sendCmdToHal(" + cmdId + ") ret=" + ret);
        } finally {
            try {
                hwp.getMethod("release").invoke(rep);
            } catch (Throwable ignored) {
            }
        }
    }

    // ---- Honor touchscreen ITouchscreen@1.0 hwSetFeatureConfig (FP zone touch enable/disable) ----

    private static synchronized void sendTpFpConfig(String cfg) {
        try {
            if (sTp == null) {
                sTp = Class.forName("android.os.HwBinder")
                        .getMethod("getService", String.class, String.class)
                        .invoke(null, TP_IFACE_10, "default");
            }
            if (sTp != null) {
                transactSetTpFeature(sTp, cfg);
                return;
            }
        } catch (Throwable t) {
            sTp = null;
            try {
                Object retry = Class.forName("android.os.HwBinder")
                        .getMethod("getService", String.class, String.class)
                        .invoke(null, TP_IFACE_10, "default");
                if (retry != null) {
                    sTp = retry;
                    transactSetTpFeature(retry, cfg);
                    return;
                }
            } catch (Throwable t2) {
                Log.w(TAG, "setTpFpMode(" + cfg + ") hidl failed, trying sysfs fallback", t2);
            }
        }
        writeTpSysfsFallback(cfg);
    }

    private static void transactSetTpFeature(Object binder, String cfg) throws Throwable {
        Class<?> ihb = Class.forName("android.os.IHwBinder");
        Class<?> hwp = Class.forName("android.os.HwParcel");
        Object req = hwp.getConstructor().newInstance();
        Object rep = hwp.getConstructor().newInstance();
        try {
            hwp.getMethod("writeInterfaceToken", String.class).invoke(req, TP_IFACE_10);
            hwp.getMethod("writeInt32", int.class).invoke(req, TP_FEATURE_FP_SWITCH);
            hwp.getMethod("writeString", String.class).invoke(req, cfg);
            ihb.getMethod("transact", int.class, hwp, hwp, int.class)
                    .invoke(binder, TP_TX_SET_FEATURE_CONFIG, req, rep, 0);
            hwp.getMethod("verifySuccess").invoke(rep);
            hwp.getMethod("releaseTemporaryStorage").invoke(req);
            int ret = (Integer) hwp.getMethod("readInt32").invoke(rep);
            Log.i(TAG, "setTpFpMode(" + cfg + ") hidl ret=" + ret);
        } finally {
            try {
                hwp.getMethod("release").invoke(rep);
            } catch (Throwable ignored) {
            }
        }
    }

    private static void writeTpSysfsFallback(String cfg) {
        try (FileOutputStream out = new FileOutputStream(TP_SYSFS_FALLBACK)) {
            out.write(cfg.getBytes("US-ASCII"));
            Log.i(TAG, "setTpFpMode(" + cfg + ") sysfs fallback ok");
        } catch (Throwable t) {
            Log.w(TAG, "setTpFpMode(" + cfg + ") sysfs fallback failed", t);
        }
    }

    private static Object getPowerService() throws Throwable {
        Class<?> sm = Class.forName("android.os.ServiceManager");
        IBinder b = (IBinder) sm.getMethod("getService", String.class).invoke(null, POWER_SERVICE);
        if (b == null) {
            Log.w(TAG, "no " + POWER_SERVICE);
            return null;
        }
        Class<?> stub = Class.forName("android.os.IPowerManager$Stub");
        return stub.getMethod("asInterface", IBinder.class).invoke(null, b);
    }

    // ---- Handle persistence ----

    private static byte[] readHandle() {
        try {
            File f = new File(sDir, HANDLE_FILE);
            if (!f.isFile()) {
                return null;
            }
            long n = f.length();
            if (n <= 0 || n > 4096) {
                return null;
            }
            byte[] b = new byte[(int) n];
            try (FileInputStream in = new FileInputStream(f)) {
                int off = 0;
                int r;
                while (off < b.length && (r = in.read(b, off, b.length - off)) > 0) {
                    off += r;
                }
                return off == b.length ? b : null;
            }
        } catch (Throwable t) {
            return null;
        }
    }

    private static void writeHandle(byte[] handle) {
        try {
            File tmp = new File(sDir, HANDLE_FILE + ".tmp");
            try (FileOutputStream out = new FileOutputStream(tmp)) {
                out.write(handle);
                out.getFD().sync();
            }
            tmp.renameTo(new File(sDir, HANDLE_FILE));
        } catch (Throwable t) {
            Log.w(TAG, "writeHandle failed", t);
        }
    }
}
