package dev.honorlineage.bypasscharge;

import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.PowerManager;
import android.os.SystemClock;
import android.service.quicksettings.Tile;
import android.service.quicksettings.TileService;
import android.util.Log;

import java.util.Locale;

public final class ChargeControlTileService extends TileService
        implements ChargeRuntime.StateListener {
    private static final String TAG = "ChargeControlTile";
    private static final long BATTERY_REFRESH_THROTTLE_MS = 3000L;

    private final ChargeRuntime runtime = ChargeRuntime.get();
    private volatile boolean lastUsbOnline;
    private boolean receiverRegistered;

    private final BroadcastReceiver stateReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            String action = intent.getAction();
            if (Intent.ACTION_POWER_CONNECTED.equals(action)
                    || Intent.ACTION_POWER_DISCONNECTED.equals(action)) {
                boolean plugged = Intent.ACTION_POWER_CONNECTED.equals(action);
                lastUsbOnline = plugged;
                Intent sticky = ChargeRuntime.getStickyBatteryIntent(context);
                ChargeController.ChargeState merged = ChargeController.mergeStickyBattery(
                        context, runtime.getBaseState(context), sticky);
                if (merged.usbOnline != plugged) {
                    merged = new ChargeController.ChargeState(
                            merged.rootOk, merged.bypassOn, plugged, merged.powerSaveOn,
                            merged.speedMode, merged.capacityPct, merged.tempC,
                            plugged ? merged.batteryStatus : "Discharging",
                            merged.battMa, plugged ? merged.watts : 0.0,
                            plugged ? merged.busVolts : 0.0, plugged ? merged.busAmps : 0.0);
                }
                runtime.publish(merged);
                runtime.refreshAsync(context, true);
            } else if (Intent.ACTION_BATTERY_CHANGED.equals(action)) {
                ChargeController.ChargeState merged = runtime.mergeAndPublish(context, intent);
                boolean plugChanged = merged.usbOnline != lastUsbOnline;
                lastUsbOnline = merged.usbOnline;
                long now = SystemClock.elapsedRealtime();
                if (plugChanged || (now - runtime.lastRefreshMs()) >= BATTERY_REFRESH_THROTTLE_MS) {
                    runtime.refreshAsync(context, plugChanged);
                }
            } else if (PowerManager.ACTION_POWER_SAVE_MODE_CHANGED.equals(action)) {
                runtime.refreshPowerSaveOnly(context);
            }
        }
    };

    @Override
    public void onStartListening() {
        super.onStartListening();
        runtime.addListener(this);
        registerStateReceiver();
        ChargeController.ChargeState snap = runtime.getSnapshot(this);
        lastUsbOnline = snap.usbOnline;
        renderTile(snap);
        runtime.refreshAsync(this, true);
    }

    @Override
    public void onStopListening() {
        unregisterStateReceiver();
        runtime.removeListener(this);
        super.onStopListening();
    }

    @Override
    public void onClick() {
        super.onClick();
        Intent intent = new Intent(this, ChargePanelActivity.class);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        PendingIntent pi = PendingIntent.getActivity(
                this,
                0,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        try {
            startActivityAndCollapse(pi);
        } catch (Exception e) {
            Log.w(TAG, "startActivityAndCollapse failed", e);
        }
    }

    @Override
    public void onDestroy() {
        unregisterStateReceiver();
        runtime.removeListener(this);
        super.onDestroy();
    }

    @Override
    public void onStateChanged(ChargeController.ChargeState state) {
        renderTile(state);
    }

    private void registerStateReceiver() {
        if (receiverRegistered) {
            return;
        }
        IntentFilter filter = new IntentFilter();
        filter.addAction(Intent.ACTION_POWER_CONNECTED);
        filter.addAction(Intent.ACTION_POWER_DISCONNECTED);
        filter.addAction(Intent.ACTION_BATTERY_CHANGED);
        filter.addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED);
        try {
            registerReceiver(stateReceiver, filter, Context.RECEIVER_NOT_EXPORTED);
            receiverRegistered = true;
        } catch (Exception e) {
            Log.w(TAG, "registerReceiver failed", e);
        }
    }

    private void unregisterStateReceiver() {
        if (!receiverRegistered) {
            return;
        }
        try {
            unregisterReceiver(stateReceiver);
        } catch (Exception ignored) {
        }
        receiverRegistered = false;
    }

    private void renderTile(ChargeController.ChargeState state) {
        Tile tile = getQsTile();
        if (tile == null || state == null) {
            return;
        }
        tile.setLabel("Charging");
        String modeLabel = ChargeController.modeShortLabel(state.speedMode);
        if (!state.rootOk) {
            tile.setState(Tile.STATE_INACTIVE);
            tile.setSubtitle("Root required");
        } else if (state.bypassOn) {
            tile.setState(Tile.STATE_ACTIVE);
            tile.setSubtitle(state.usbOnline
                    ? ("Bypass • " + state.battMa + " mA")
                    : "Bypass • No USB");
        } else if (state.usbOnline) {
            tile.setState(Tile.STATE_ACTIVE);
            if (state.isBatteryFull()) {
                tile.setSubtitle("Full");
            } else if (state.isActivelyCharging()) {
                tile.setSubtitle(String.format(Locale.US, "%s • %.0fW", modeLabel, state.watts));
            } else {
                tile.setSubtitle(modeLabel);
            }
        } else if (state.powerSaveOn) {
            tile.setState(Tile.STATE_ACTIVE);
            tile.setSubtitle("Battery Saver");
        } else {
            tile.setState(Tile.STATE_INACTIVE);
            tile.setSubtitle(modeLabel);
        }
        tile.updateTile();
    }
}
