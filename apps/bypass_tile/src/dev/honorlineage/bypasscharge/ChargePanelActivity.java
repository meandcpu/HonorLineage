package dev.honorlineage.bypasscharge;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.Drawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.text.TextUtils;
import android.util.DisplayMetrics;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.view.WindowManager;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.window.OnBackInvokedCallback;
import android.window.OnBackInvokedDispatcher;

import java.util.Locale;

public final class ChargePanelActivity extends Activity implements ChargeRuntime.StateListener {
    private static final long POLL_MS = 2000L;
    private static final long BATTERY_REFRESH_THROTTLE_MS = 1800L;

    private final ChargeRuntime runtime = ChargeRuntime.get();
    private final Handler mainHandler = new Handler(Looper.getMainLooper());

    private M3Colors colors;
    private LinearLayout cardView;
    private TextView headerSubtitle;

    private LinearLayout bypassRow;
    private ImageView bypassIcon;
    private TextView bypassSubtitle;
    private M3SwitchView bypassSwitch;

    private LinearLayout powerSaveRow;
    private ImageView powerSaveIcon;
    private TextView powerSaveSubtitle;
    private M3SwitchView powerSaveSwitch;

    private ModeRow fastRow;
    private ModeRow balancedRow;
    private ModeRow slowRow;
    private TextView footerTelemetry;

    private ChargeController.ChargeState currentState;
    private boolean lastUsbOnline;
    private boolean receiverRegistered;
    private OnBackInvokedCallback backCallback;

    private final Runnable followUpFast = () -> runtime.refreshAsync(this, true);
    private final Runnable followUpLate = () -> runtime.refreshAsync(this, true);
    private final Runnable pollRunnable = new Runnable() {
        @Override
        public void run() {
            if (isFinishing() || isDestroyed()) {
                return;
            }
            runtime.refreshAsync(ChargePanelActivity.this, false);
            mainHandler.postDelayed(this, POLL_MS);
        }
    };

    private final BroadcastReceiver receiver = new BroadcastReceiver() {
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
                scheduleFollowUpFast();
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

    private static final class ModeRow {
        final String mode;
        final String defaultSubtitle;
        final LinearLayout container;
        final ImageView icon;
        final TextView title;
        final TextView subtitle;
        final ImageView check;

        ModeRow(
                String mode,
                String defaultSubtitle,
                LinearLayout container,
                ImageView icon,
                TextView title,
                TextView subtitle,
                ImageView check) {
            this.mode = mode;
            this.defaultSubtitle = defaultSubtitle;
            this.container = container;
            this.icon = icon;
            this.title = title;
            this.subtitle = subtitle;
            this.check = check;
        }
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        requestWindowFeature(Window.FEATURE_NO_TITLE);
        setFinishOnTouchOutside(true);
        setShowWhenLocked(true);

        colors = M3Colors.from(this);
        currentState = runtime.getSnapshot(this);
        lastUsbOnline = currentState.usbOnline;

        buildUi();
        configureWindow();
        updateUi(currentState, false);
        registerBackHandler();
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        updateUi(runtime.getSnapshot(this), false);
        runtime.refreshAsync(this, true);
    }

    @Override
    protected void onResume() {
        super.onResume();
        runtime.addListener(this);
        registerStateReceiver();
        ChargeController.ChargeState snap = runtime.getSnapshot(this);
        lastUsbOnline = snap.usbOnline;
        updateUi(snap, false);
        runtime.refreshAsync(this, true);
        mainHandler.removeCallbacks(pollRunnable);
        mainHandler.postDelayed(pollRunnable, POLL_MS);
    }

    @Override
    protected void onPause() {
        mainHandler.removeCallbacks(pollRunnable);
        cancelFollowUps();
        unregisterStateReceiver();
        runtime.removeListener(this);
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        if (backCallback != null) {
            try {
                getOnBackInvokedDispatcher().unregisterOnBackInvokedCallback(backCallback);
            } catch (Exception ignored) {
            }
            backCallback = null;
        }
        mainHandler.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    @Override
    public void onStateChanged(ChargeController.ChargeState state) {
        if (isFinishing() || isDestroyed()) {
            return;
        }
        updateUi(state, true);
    }

    private void registerBackHandler() {
        backCallback = this::finish;
        getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                OnBackInvokedDispatcher.PRIORITY_DEFAULT, backCallback);
    }

    private void configureWindow() {
        Window window = getWindow();
        if (window == null) {
            return;
        }
        window.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
        window.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND);
        WindowManager.LayoutParams lp = window.getAttributes();
        DisplayMetrics dm = getResources().getDisplayMetrics();
        lp.width = Math.min(dm.widthPixels - M3Colors.dp(this, 32), M3Colors.dp(this, 380));
        lp.height = WindowManager.LayoutParams.WRAP_CONTENT;
        lp.gravity = Gravity.CENTER;
        lp.dimAmount = 0.62f;
        window.setAttributes(lp);
    }

    private void buildUi() {
        int dp4 = M3Colors.dp(this, 4);
        int dp8 = M3Colors.dp(this, 8);
        int dp12 = M3Colors.dp(this, 12);
        int dp16 = M3Colors.dp(this, 16);
        int dp18 = M3Colors.dp(this, 18);
        int dp20 = M3Colors.dp(this, 20);
        int dp24 = M3Colors.dp(this, 24);
        int dp28 = M3Colors.dp(this, 28);

        cardView = new LinearLayout(this);
        cardView.setOrientation(LinearLayout.VERTICAL);
        cardView.setBackground(M3Colors.roundRect(colors.surfaceContainerHigh, dp28));
        cardView.setPadding(dp16, dp24, dp16, dp20);

        // Centered Header
        TextView titleView = new TextView(this);
        titleView.setText("Charge Control");
        titleView.setTextColor(colors.onSurface);
        titleView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f);
        titleView.setTypeface(Typeface.create("sans-serif", Typeface.NORMAL));
        titleView.setGravity(Gravity.CENTER_HORIZONTAL);
        cardView.addView(titleView, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        headerSubtitle = new TextView(this);
        headerSubtitle.setTextColor(colors.onSurfaceVariant);
        headerSubtitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f);
        headerSubtitle.setGravity(Gravity.CENTER_HORIZONTAL);
        headerSubtitle.setSingleLine(true);
        headerSubtitle.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        subLp.topMargin = dp4;
        cardView.addView(headerSubtitle, subLp);

        // Subtle divider
        View divider = new View(this);
        divider.setBackgroundColor(M3Colors.withAlpha(colors.outlineVariant, 0.7f));
        LinearLayout.LayoutParams divLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, M3Colors.dp(this, 1));
        divLp.topMargin = dp16;
        divLp.bottomMargin = dp8;
        divLp.leftMargin = dp12;
        divLp.rightMargin = dp12;
        cardView.addView(divider, divLp);

        // Toggle Row 1: Bypass Charging
        bypassRow = createToggleRow(
                R.drawable.ic_bypass_charge,
                "Bypass Charging",
                dp8, dp12, dp16, dp24, dp28,
                refs -> {
                    bypassIcon = refs.icon;
                    bypassSubtitle = refs.subtitle;
                    bypassSwitch = refs.sw;
                });
        bypassRow.setOnClickListener(v -> {
            if (currentState == null || !currentState.rootOk) return;
            if (!currentState.usbOnline && !currentState.bypassOn) return;
            runtime.setBypass(this, !currentState.bypassOn, this::scheduleFollowUps);
        });
        cardView.addView(bypassRow, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        // Toggle Row 2: Battery Saver
        powerSaveRow = createToggleRow(
                R.drawable.ic_battery_saver,
                "Battery Saver",
                dp8, dp12, dp16, dp24, dp28,
                refs -> {
                    powerSaveIcon = refs.icon;
                    powerSaveSubtitle = refs.subtitle;
                    powerSaveSwitch = refs.sw;
                });
        powerSaveRow.setOnClickListener(v -> {
            if (currentState == null || !currentState.rootOk) return;
            if (currentState.usbOnline && !currentState.powerSaveOn) return;
            runtime.setPowerSave(this, !currentState.powerSaveOn, this::scheduleFollowUps);
        });
        LinearLayout.LayoutParams psLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        psLp.topMargin = M3Colors.dp(this, 2);
        cardView.addView(powerSaveRow, psLp);

        // Speed Mode section
        TextView sectionLabel = new TextView(this);
        sectionLabel.setText("Charging Speed");
        sectionLabel.setTextColor(colors.onSurfaceVariant);
        sectionLabel.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        sectionLabel.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        LinearLayout.LayoutParams secLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        secLp.topMargin = dp12;
        secLp.bottomMargin = dp4;
        secLp.leftMargin = dp12;
        cardView.addView(sectionLabel, secLp);

        fastRow = createModeRow(
                ChargeController.MODE_FAST,
                R.drawable.ic_speed_fast,
                "Fast (80W)",
                "4:1 SuperCharge Turbo • Fastest");
        balancedRow = createModeRow(
                ChargeController.MODE_BALANCED,
                R.drawable.ic_speed_balanced,
                "Balanced (~25W)",
                "2:1 fast charge • Balanced thermals");
        slowRow = createModeRow(
                ChargeController.MODE_SLOW,
                R.drawable.ic_speed_slow,
                "Slow (~7–10W)",
                "Cool charging • Battery longevity");

        cardView.addView(fastRow.container, modeRowLayoutParams(0));
        cardView.addView(balancedRow.container, modeRowLayoutParams(dp4));
        cardView.addView(slowRow.container, modeRowLayoutParams(dp4));

        // Footer
        LinearLayout footer = new LinearLayout(this);
        footer.setOrientation(LinearLayout.HORIZONTAL);
        footer.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams footerLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        footerLp.topMargin = dp18;
        footerLp.leftMargin = dp12;
        footerLp.rightMargin = dp4;

        footerTelemetry = new TextView(this);
        footerTelemetry.setTextColor(colors.onSurfaceVariant);
        footerTelemetry.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        footerTelemetry.setSingleLine(true);
        footerTelemetry.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams telLp = new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        telLp.rightMargin = dp12;
        footer.addView(footerTelemetry, telLp);

        TextView doneBtn = new TextView(this);
        doneBtn.setText("Done");
        doneBtn.setTextColor(colors.onPrimary);
        doneBtn.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f);
        doneBtn.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        doneBtn.setGravity(Gravity.CENTER);
        doneBtn.setMinHeight(M3Colors.dp(this, 40));
        doneBtn.setPadding(dp24, 0, dp24, 0);
        doneBtn.setBackground(M3Colors.ripple(
                colors.rippleOnPrimary, M3Colors.roundRect(colors.primary, dp20), dp20));
        doneBtn.setClickable(true);
        doneBtn.setFocusable(true);
        doneBtn.setOnClickListener(v -> finish());
        footer.addView(doneBtn, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, M3Colors.dp(this, 40)));

        cardView.addView(footer, footerLp);
        setContentView(cardView);
    }

    private interface ToggleRefsConsumer {
        void accept(ToggleRefs refs);
    }

    private static final class ToggleRefs {
        final ImageView icon;
        final TextView subtitle;
        final M3SwitchView sw;

        ToggleRefs(ImageView icon, TextView subtitle, M3SwitchView sw) {
            this.icon = icon;
            this.subtitle = subtitle;
            this.sw = sw;
        }
    }

    private LinearLayout createToggleRow(
            int iconRes,
            String titleText,
            int dp8,
            int dp12,
            int dp16,
            int dp24,
            int dp28,
            ToggleRefsConsumer consumer) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setMinimumHeight(M3Colors.dp(this, 60));
        row.setPadding(dp12, dp8, dp12, dp8);
        row.setBackground(M3Colors.ripple(colors.rippleOnSurface, null, dp28));
        row.setClickable(true);
        row.setFocusable(true);

        ImageView icon = createIcon(iconRes, dp24);
        row.addView(icon, new LinearLayout.LayoutParams(dp24, dp24));

        LinearLayout textCol = new LinearLayout(this);
        textCol.setOrientation(LinearLayout.VERTICAL);
        LinearLayout.LayoutParams textLp = new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        textLp.leftMargin = dp16;
        textLp.rightMargin = dp12;

        TextView title = new TextView(this);
        title.setText(titleText);
        title.setTextColor(colors.onSurface);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f);
        title.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        textCol.addView(title);

        TextView sub = new TextView(this);
        sub.setTextColor(colors.onSurfaceVariant);
        sub.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f);
        sub.setSingleLine(true);
        sub.setEllipsize(TextUtils.TruncateAt.END);
        textCol.addView(sub);
        row.addView(textCol, textLp);

        M3SwitchView sw = new M3SwitchView(this, colors);
        row.addView(sw, new LinearLayout.LayoutParams(
                M3Colors.dp(this, 52), M3Colors.dp(this, 32)));

        consumer.accept(new ToggleRefs(icon, sub, sw));
        return row;
    }

    private LinearLayout.LayoutParams modeRowLayoutParams(int topMarginPx) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.topMargin = topMarginPx;
        return lp;
    }

    private ModeRow createModeRow(String mode, int iconRes, String titleText, String defaultSub) {
        int dp8 = M3Colors.dp(this, 8);
        int dp12 = M3Colors.dp(this, 12);
        int dp16 = M3Colors.dp(this, 16);
        int dp22 = M3Colors.dp(this, 22);
        int dp24 = M3Colors.dp(this, 24);

        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setMinimumHeight(M3Colors.dp(this, 62));
        row.setPadding(dp16, dp8, dp16, dp8);
        row.setClickable(true);
        row.setFocusable(true);

        ImageView icon = createIcon(iconRes, dp24);
        row.addView(icon, new LinearLayout.LayoutParams(dp24, dp24));

        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        LinearLayout.LayoutParams colLp = new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        colLp.leftMargin = dp16;
        colLp.rightMargin = dp12;

        TextView title = new TextView(this);
        title.setText(titleText);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15.5f);
        title.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        col.addView(title);

        TextView sub = new TextView(this);
        sub.setText(defaultSub);
        sub.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f);
        sub.setSingleLine(true);
        sub.setEllipsize(TextUtils.TruncateAt.END);
        col.addView(sub);
        row.addView(col, colLp);

        ImageView check = createIcon(R.drawable.ic_check, dp22);
        row.addView(check, new LinearLayout.LayoutParams(dp22, dp22));

        row.setOnClickListener(v -> runtime.setSpeedMode(this, mode, this::scheduleFollowUps));
        return new ModeRow(mode, defaultSub, row, icon, title, sub, check);
    }

    private ImageView createIcon(int resId, int sizePx) {
        ImageView iv = new ImageView(this);
        Drawable d = getDrawable(resId);
        iv.setImageDrawable(d);
        iv.setScaleType(ImageView.ScaleType.FIT_CENTER);
        iv.setMinimumWidth(sizePx);
        iv.setMinimumHeight(sizePx);
        return iv;
    }

    private void updateUi(ChargeController.ChargeState state, boolean animateSwitches) {
        if (state == null) {
            return;
        }
        this.currentState = state;

        // Header summary
        StringBuilder hdr = new StringBuilder();
        if (state.capacityPct >= 0) {
            hdr.append('%').append(state.capacityPct);
        }
        if (state.tempC > 1.0) {
            if (hdr.length() > 0) hdr.append(" • ");
            hdr.append(String.format(Locale.US, "%.1f°C", state.tempC));
        }
        if (hdr.length() > 0) hdr.append(" • ");
        if (!state.rootOk) {
            hdr.append("KSU root permission required");
        } else if (state.bypassOn) {
            hdr.append(state.usbOnline
                    ? ("Bypass active (" + state.battMa + " mA)")
                    : "Bypass active • No USB");
        } else if (state.usbOnline) {
            if (state.isBatteryFull()) {
                hdr.append("Full (").append(state.battMa).append(" mA)");
            } else if (state.isActivelyCharging()) {
                hdr.append(String.format(Locale.US, "%.0fW • %s",
                        state.watts, ChargeController.modeShortLabel(state.speedMode)));
            } else {
                hdr.append("Connected • ").append(ChargeController.modeShortLabel(state.speedMode));
            }
        } else if (state.powerSaveOn) {
            hdr.append("Battery Saver on");
        } else {
            hdr.append("Charger disconnected");
        }
        headerSubtitle.setText(hdr.toString());

        // Bypass row
        boolean bypassEnabled = state.rootOk && (state.usbOnline || state.bypassOn);
        bypassRow.setEnabled(bypassEnabled);
        bypassRow.setAlpha(bypassEnabled ? 1f : 0.65f);
        bypassSwitch.setEnabled(bypassEnabled);
        bypassSwitch.setChecked(state.bypassOn, animateSwitches);
        bypassIcon.setImageTintList(ColorStateList.valueOf(
                state.bypassOn ? colors.primary : colors.onSurfaceVariant));
        if (state.bypassOn) {
            bypassSubtitle.setText(state.usbOnline
                    ? ("Active • Powered by adapter (" + state.battMa + " mA)")
                    : "Active • USB disconnected");
        } else if (state.usbOnline) {
            bypassSubtitle.setText("Run directly from charger without charging battery");
        } else {
            bypassSubtitle.setText("Connect a USB cable");
        }

        // Battery Saver row
        boolean powerSaveEnabled = state.rootOk && (!state.usbOnline || state.powerSaveOn);
        powerSaveRow.setEnabled(powerSaveEnabled);
        powerSaveRow.setAlpha(powerSaveEnabled ? 1f : 0.65f);
        powerSaveSwitch.setEnabled(powerSaveEnabled);
        powerSaveSwitch.setChecked(state.powerSaveOn, animateSwitches);
        powerSaveIcon.setImageTintList(ColorStateList.valueOf(
                state.powerSaveOn ? colors.primary : colors.onSurfaceVariant));
        if (state.powerSaveOn) {
            powerSaveSubtitle.setText("Active • Background restricted");
        } else if (state.usbOnline) {
            powerSaveSubtitle.setText("Disabled while charging");
        } else {
            powerSaveSubtitle.setText("Enable to extend battery life");
        }

        // Mode rows
        updateModeRow(fastRow, state);
        updateModeRow(balancedRow, state);
        updateModeRow(slowRow, state);

        // Footer telemetry
        if (!state.rootOk) {
            footerTelemetry.setText("Grant KernelSU Next root");
        } else if (state.usbOnline) {
            if (state.busVolts > 0.5 && state.busAmps > 0.01) {
                footerTelemetry.setText(String.format(Locale.US,
                        "USB %.1fV • %.2fA • Battery %d mA", state.busVolts, state.busAmps, state.battMa));
            } else {
                footerTelemetry.setText(String.format(Locale.US,
                        "USB connected • Battery %d mA", state.battMa));
            }
        } else {
            footerTelemetry.setText("No cable connected");
        }
    }

    private void updateModeRow(ModeRow row, ChargeController.ChargeState state) {
        boolean selected = row.mode.equals(state.speedMode);
        float pillRadius = M3Colors.dp(this, 32);
        if (selected) {
            row.container.setBackground(M3Colors.ripple(
                    M3Colors.withAlpha(colors.onSecondaryContainer, 0.14f),
                    M3Colors.roundRect(colors.secondaryContainer, pillRadius),
                    pillRadius));
            row.icon.setImageTintList(ColorStateList.valueOf(colors.onSecondaryContainer));
            row.title.setTextColor(colors.onSecondaryContainer);
            row.subtitle.setTextColor(M3Colors.withAlpha(colors.onSecondaryContainer, 0.82f));
            row.check.setImageTintList(ColorStateList.valueOf(colors.onSecondaryContainer));
            row.check.setVisibility(View.VISIBLE);
            if (state.bypassOn) {
                row.subtitle.setText("Selected • When bypass is off");
            } else if (state.isBatteryFull()) {
                row.subtitle.setText("Selected • Charge complete");
            } else if (state.isActivelyCharging()) {
                row.subtitle.setText(String.format(Locale.US, "Selected • %.0fW active", state.watts));
            } else {
                row.subtitle.setText("Selected • " + row.defaultSubtitle);
            }
        } else {
            row.container.setBackground(M3Colors.ripple(
                    colors.rippleOnSurface, null, pillRadius));
            row.icon.setImageTintList(ColorStateList.valueOf(colors.onSurfaceVariant));
            row.title.setTextColor(colors.onSurface);
            row.subtitle.setTextColor(colors.onSurfaceVariant);
            row.check.setVisibility(View.INVISIBLE);
            row.subtitle.setText(row.defaultSubtitle);
        }
    }

    private void cancelFollowUps() {
        mainHandler.removeCallbacks(followUpFast);
        mainHandler.removeCallbacks(followUpLate);
    }

    private void scheduleFollowUpFast() {
        mainHandler.removeCallbacks(followUpFast);
        mainHandler.postDelayed(followUpFast, 450L);
    }

    private void scheduleFollowUps() {
        cancelFollowUps();
        mainHandler.postDelayed(followUpFast, 450L);
        mainHandler.postDelayed(followUpLate, 1500L);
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
        registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
        receiverRegistered = true;
    }

    private void unregisterStateReceiver() {
        if (!receiverRegistered) {
            return;
        }
        try {
            unregisterReceiver(receiver);
        } catch (Exception ignored) {
        }
        receiverRegistered = false;
    }
}
