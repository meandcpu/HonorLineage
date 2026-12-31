package com.android.server.audio;

import android.content.pm.PackageManager;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Log;

import java.lang.reflect.Method;
import java.util.HashSet;

/**
 * Replicates MagicOS HnRecordingActivityMonitor RECORD_SCENE dispatch in Guest LineageOS.
 *
 * Honor Audio HAL opens internal microphones on the low-gain self-algo-speaker-dmic path and
 * relies on libhonorprocessing_9.0.so (IMEDIA AGC/DRC/beamforming) for proper recording gain.
 * algorithm_normal_dnyg.xml defaults to scene="off" (GAIN=false, IMEDIA=false), so without
 * AudioSystem.setParameters("RECORD_SCENE=<scene>"), recording stays permanently bypassed.
 *
 * Must remain a single top-level class with no inner classes or lambdas so compile_java_to_smali
 * emits strictly 1 .class and 1 .smali file.
 */
public final class HonorGuestRecordScene implements Runnable {
    private static final String TAG = "HonorGuestRecordScene";

    private static final int EVENT_START = 0;
    private static final int EVENT_UPDATE = 2;

    private static final int SRC_DEFAULT = 0;
    private static final int SRC_MIC = 1;
    private static final int SRC_CAMCORDER = 5;

    private static final long SEED_DELAY_MS = 3000L;

    private static final HashSet<String> VOICE_MSG = new HashSet<String>();
    private static final HashSet<String> VIDEO_MSG = new HashSet<String>();
    private static final HashSet<String> KARAOKE = new HashSet<String>();
    private static final HashSet<String> LIVE = new HashSet<String>();
    private static final HashSet<String> SKIP_APPS = new HashSet<String>();

    private static Handler sHandler;
    private static volatile Method sSetParameters;

    private final String mParam;

    static {
        VOICE_MSG.add("com.whatsapp");
        VOICE_MSG.add("com.whatsapp.w4b");
        VOICE_MSG.add("org.telegram.messenger");
        VOICE_MSG.add("com.twitter.android");
        VOICE_MSG.add("com.facebook.orca");
        VOICE_MSG.add("com.tencent.mm");
        VOICE_MSG.add("com.tencent.mm:tools");
        VOICE_MSG.add("com.tencent.mobileqq");
        VOICE_MSG.add("com.tencent.mobileqq:peak");
        VOICE_MSG.add("com.hihonor.screenrecorder");
        VOICE_MSG.add("com.viber.voip");

        VIDEO_MSG.add("com.instagram.android");
        VIDEO_MSG.add("com.facebook.katana");
        VIDEO_MSG.add("com.snapchat.android");
        VIDEO_MSG.add("com.zhiliaoapp.musically");
        VIDEO_MSG.add("com.ss.android.ugc.trill");
        VIDEO_MSG.add("com.ss.android.ugc.aweme");
        VIDEO_MSG.add("com.ss.android.ugc.live");
        VIDEO_MSG.add("com.tencent.weishi");
        VIDEO_MSG.add("com.filmic.filmicpro");
        VIDEO_MSG.add("video.vue.android");

        KARAOKE.add("com.smule.singandroid");
        KARAOKE.add("com.starmakerinteractive.starmaker");
        KARAOKE.add("com.famousbluemedia.yokee");
        KARAOKE.add("com.tencent.karaoke");
        KARAOKE.add("com.changba");
        KARAOKE.add("com.audiocn.karaok");
        KARAOKE.add("com.app.hero.ui");
        KARAOKE.add("cn.banshenggua.aichang");
        KARAOKE.add("com.kugou.android.ktvapp");
        KARAOKE.add("com.evideo.MobileKTV");
        KARAOKE.add("com.quchangkeji.tosingpk");
        KARAOKE.add("cn.mchang");
        KARAOKE.add("cn.kuwo.sing");

        LIVE.add("air.tv.douyu.android");
        LIVE.add("com.duowan.mobile");
        LIVE.add("com.meelive.ingkee");
        LIVE.add("tv.xiaoka.live");

        // Mirrors MagicOS off_5px, intentionally excluding com.android.soundrecorder so
        // AOSP/LineageOS recorders still receive RECORD_SCENE=default AGC.
        SKIP_APPS.add("com.hihonor.camera");
        SKIP_APPS.add("com.hihonor.soundrecorder");
        SKIP_APPS.add("com.hihonor.health");
        SKIP_APPS.add("com.hihonor.mirror");
        SKIP_APPS.add("com.android.hwmirror");
        SKIP_APPS.add("com.google.android.googlequicksearchbox");
        SKIP_APPS.add("com.hihonor.mmitest");
        SKIP_APPS.add("com.hihonor.mmiautotest");
        SKIP_APPS.add("android.camera.cts");
        SKIP_APPS.add("android.media.cts");
        SKIP_APPS.add("android.media.audio.cts");
        SKIP_APPS.add("com.android.cts.verifier");
    }

    private HonorGuestRecordScene(String param) {
        mParam = param;
    }

    private static Handler ensureHandler() {
        if (sHandler == null) {
            HandlerThread ht = new HandlerThread("HonorRecordScene");
            ht.start();
            sHandler = new Handler(ht.getLooper());
        }
        return sHandler;
    }

    public static void seedDefault() {
        try {
            synchronized (HonorGuestRecordScene.class) {
                Handler h = ensureHandler();
                h.postDelayed(new HonorGuestRecordScene("RECORD_SCENE=default"), SEED_DELAY_MS);
            }
        } catch (Throwable t) {
            try {
                Log.w(TAG, "seedDefault failed: " + t);
            } catch (Throwable ignored) {
            }
        }
    }

    public static void onRecordingEvent(PackageManager pm, int event, int uid, int source,
            boolean silenced) {
        try {
            if (silenced) {
                return;
            }
            if (event != EVENT_START && event != EVENT_UPDATE) {
                return;
            }
            if (source != SRC_DEFAULT && source != SRC_MIC && source != SRC_CAMCORDER) {
                return;
            }

            String pkg = "";
            if (pm != null) {
                String[] pkgs = pm.getPackagesForUid(uid);
                if (pkgs != null && pkgs.length == 1 && pkgs[0] != null) {
                    pkg = pkgs[0];
                }
            }

            if (SKIP_APPS.contains(pkg)) {
                return;
            }

            String scene;
            if (VOICE_MSG.contains(pkg)) {
                scene = "voice_message";
            } else if (VIDEO_MSG.contains(pkg)) {
                scene = "video_message";
            } else if (KARAOKE.contains(pkg)) {
                scene = "karaoke";
            } else if (LIVE.contains(pkg)) {
                scene = "live_telecast";
            } else {
                scene = "default";
            }

            String param = "RECORD_SCENE=" + scene;
            synchronized (HonorGuestRecordScene.class) {
                Handler h = ensureHandler();
                h.removeCallbacksAndMessages(null);
                h.post(new HonorGuestRecordScene(param));
            }
        } catch (Throwable t) {
            try {
                Log.w(TAG, "onRecordingEvent failed: " + t);
            } catch (Throwable ignored) {
            }
        }
    }

    @Override
    public void run() {
        try {
            Method m = sSetParameters;
            if (m == null) {
                Class<?> cls = Class.forName("android.media.AudioSystem");
                m = cls.getMethod("setParameters", String.class);
                sSetParameters = m;
            }
            Object rc = m.invoke(null, mParam);
            Log.i(TAG, "set " + mParam + " -> rc=" + rc);
        } catch (Throwable t) {
            try {
                Log.w(TAG, "set " + mParam + " failed: " + t);
            } catch (Throwable ignored) {
            }
        }
    }
}
