package dev.honorlineage.bypasscharge;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.service.quicksettings.TileService;
import android.util.Log;

import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

final class ChargeRuntime {
    private static final String TAG = "ChargeControlRT";
    private static final ChargeRuntime INSTANCE = new ChargeRuntime();

    interface StateListener {
        void onStateChanged(ChargeController.ChargeState state);
    }

    private final RootShell rootShell = new RootShell();
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final CopyOnWriteArrayList<StateListener> listeners = new CopyOnWriteArrayList<>();

    private volatile ChargeController.ChargeState cachedState;
    private volatile long lastSysfsRefreshMs;
    private volatile int opGeneration;

    static ChargeRuntime get() {
        return INSTANCE;
    }

    private ChargeRuntime() {
    }

    void addListener(StateListener listener) {
        listeners.addIfAbsent(listener);
    }

    void removeListener(StateListener listener) {
        listeners.remove(listener);
    }

    ChargeController.ChargeState getSnapshot(Context ctx) {
        ChargeController.ChargeState base = cachedState;
        if (base == null) {
            base = ChargeController.ChargeState.initial(ctx.getApplicationContext());
        }
        Intent sticky = getStickyBatteryIntent(ctx.getApplicationContext());
        return ChargeController.mergeStickyBattery(ctx.getApplicationContext(), base, sticky);
    }

    ChargeController.ChargeState getBaseState(Context ctx) {
        ChargeController.ChargeState base = cachedState;
        return base != null ? base : ChargeController.ChargeState.initial(ctx.getApplicationContext());
    }

    ChargeController.ChargeState mergeAndPublish(Context ctx, Intent batteryIntent) {
        ChargeController.ChargeState merged =
                ChargeController.mergeStickyBattery(ctx.getApplicationContext(), getBaseState(ctx), batteryIntent);
        publish(merged);
        return merged;
    }

    void refreshPowerSaveOnly(Context ctx) {
        ChargeController.ChargeState updated =
                getBaseState(ctx).withPowerSave(ChargeController.isPowerSaveMode(ctx.getApplicationContext()));
        publish(updated);
    }

    long lastRefreshMs() {
        return lastSysfsRefreshMs;
    }

    void refreshAsync(Context ctx, boolean force) {
        final Context appCtx = ctx.getApplicationContext();
        long now = SystemClock.elapsedRealtime();
        if (!force && (now - lastSysfsRefreshMs) < 500L) {
            return;
        }
        final int gen = opGeneration;
        lastSysfsRefreshMs = now;
        executor.execute(() -> {
            if (gen != opGeneration) {
                return;
            }
            ChargeController.ChargeState state = ChargeController.readState(appCtx, rootShell);
            lastSysfsRefreshMs = SystemClock.elapsedRealtime();
            if (gen == opGeneration) {
                mainHandler.post(() -> publish(state));
            }
        });
    }

    void setBypass(Context ctx, boolean enable, Runnable scheduleFollowUps) {
        final Context appCtx = ctx.getApplicationContext();
        final int gen = ++opGeneration;
        publish(getSnapshot(appCtx).withBypass(enable));
        executor.execute(() -> {
            ChargeController.ChargeState updated = ChargeController.setBypass(appCtx, rootShell, enable);
            lastSysfsRefreshMs = SystemClock.elapsedRealtime();
            if (gen == opGeneration) {
                mainHandler.post(() -> {
                    publish(updated);
                    requestTileSync(appCtx);
                });
            }
        });
        if (scheduleFollowUps != null) {
            scheduleFollowUps.run();
        }
    }

    void setSpeedMode(Context ctx, String mode, Runnable scheduleFollowUps) {
        final Context appCtx = ctx.getApplicationContext();
        final int gen = ++opGeneration;
        ChargeController.saveMode(appCtx, mode);
        publish(getSnapshot(appCtx).withSpeedMode(mode));
        executor.execute(() -> {
            ChargeController.ChargeState updated = ChargeController.setSpeedMode(appCtx, rootShell, mode);
            lastSysfsRefreshMs = SystemClock.elapsedRealtime();
            if (gen == opGeneration) {
                mainHandler.post(() -> {
                    publish(updated);
                    requestTileSync(appCtx);
                });
            }
        });
        if (scheduleFollowUps != null) {
            scheduleFollowUps.run();
        }
    }

    void setPowerSave(Context ctx, boolean enable, Runnable scheduleFollowUps) {
        final Context appCtx = ctx.getApplicationContext();
        final int gen = ++opGeneration;
        publish(getSnapshot(appCtx).withPowerSave(enable));
        executor.execute(() -> {
            ChargeController.ChargeState updated = ChargeController.setPowerSave(appCtx, rootShell, enable);
            lastSysfsRefreshMs = SystemClock.elapsedRealtime();
            if (gen == opGeneration) {
                mainHandler.post(() -> {
                    publish(updated);
                    requestTileSync(appCtx);
                });
            }
        });
        if (scheduleFollowUps != null) {
            scheduleFollowUps.run();
        }
    }

    void publish(ChargeController.ChargeState state) {
        if (state == null) {
            return;
        }
        cachedState = state;
        for (StateListener l : listeners) {
            l.onStateChanged(state);
        }
    }

    void requestTileSync(Context ctx) {
        try {
            TileService.requestListeningState(
                    ctx.getApplicationContext(),
                    new ComponentName(ctx.getApplicationContext(), ChargeControlTileService.class));
        } catch (Exception e) {
            Log.w(TAG, "requestListeningState failed: " + e.getMessage());
        }
    }

    static Intent getStickyBatteryIntent(Context ctx) {
        try {
            return ctx.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        } catch (Exception e) {
            Log.w(TAG, "sticky battery read failed: " + e.getMessage());
            return null;
        }
    }
}
