package dev.honorlineage.bypasscharge;

import android.content.Context;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.util.TypedValue;

final class M3Colors {
    final int surfaceContainerHigh;
    final int surfaceContainerHighest;
    final int onSurface;
    final int onSurfaceVariant;
    final int primary;
    final int onPrimary;
    final int secondaryContainer;
    final int onSecondaryContainer;
    final int outline;
    final int outlineVariant;
    final int rippleOnSurface;
    final int rippleOnPrimary;
    final boolean isDark;

    private M3Colors(Context ctx) {
        int nightMask = ctx.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK;
        this.isDark = nightMask == Configuration.UI_MODE_NIGHT_YES;
        if (isDark) {
            surfaceContainerHigh = getColor(ctx, android.R.color.system_surface_container_high_dark, 0xFF2B2830);
            surfaceContainerHighest = getColor(ctx, android.R.color.system_surface_container_highest_dark, 0xFF36323B);
            onSurface = getColor(ctx, android.R.color.system_on_surface_dark, 0xFFE6E0E9);
            onSurfaceVariant = getColor(ctx, android.R.color.system_on_surface_variant_dark, 0xFFCAC4D0);
            primary = getColor(ctx, android.R.color.system_primary_dark, 0xFFD0BCFF);
            onPrimary = getColor(ctx, android.R.color.system_on_primary_dark, 0xFF381E72);
            secondaryContainer = getColor(ctx, android.R.color.system_secondary_container_dark, 0xFF4F378B);
            onSecondaryContainer = getColor(ctx, android.R.color.system_on_secondary_container_dark, 0xFFEADDFF);
            outline = getColor(ctx, android.R.color.system_outline_dark, 0xFF938F99);
            outlineVariant = getColor(ctx, android.R.color.system_outline_variant_dark, 0xFF49454F);
        } else {
            surfaceContainerHigh = getColor(ctx, android.R.color.system_surface_container_high_light, 0xFFECE6F0);
            surfaceContainerHighest = getColor(ctx, android.R.color.system_surface_container_highest_light, 0xFFE6E0E9);
            onSurface = getColor(ctx, android.R.color.system_on_surface_light, 0xFF1D1B20);
            onSurfaceVariant = getColor(ctx, android.R.color.system_on_surface_variant_light, 0xFF49454F);
            primary = getColor(ctx, android.R.color.system_primary_light, 0xFF6750A4);
            onPrimary = getColor(ctx, android.R.color.system_on_primary_light, 0xFFFFFFFF);
            secondaryContainer = getColor(ctx, android.R.color.system_secondary_container_light, 0xFFE8DEF8);
            onSecondaryContainer = getColor(ctx, android.R.color.system_on_secondary_container_light, 0xFF1D192B);
            outline = getColor(ctx, android.R.color.system_outline_light, 0xFF79747E);
            outlineVariant = getColor(ctx, android.R.color.system_outline_variant_light, 0xFFCAC4D0);
        }
        rippleOnSurface = withAlpha(onSurface, 0.12f);
        rippleOnPrimary = withAlpha(onPrimary, 0.16f);
    }

    static M3Colors from(Context ctx) {
        return new M3Colors(ctx);
    }

    private static int getColor(Context ctx, int resId, int fallback) {
        try {
            return ctx.getColor(resId);
        } catch (Exception ignored) {
            return fallback;
        }
    }

    static int withAlpha(int color, float alpha) {
        int a = Math.max(0, Math.min(255, Math.round(alpha * 255f)));
        return Color.argb(a, Color.red(color), Color.green(color), Color.blue(color));
    }

    static int blend(int from, int to, float t) {
        float c = Math.max(0f, Math.min(1f, t));
        int a = Math.round(Color.alpha(from) + (Color.alpha(to) - Color.alpha(from)) * c);
        int r = Math.round(Color.red(from) + (Color.red(to) - Color.red(from)) * c);
        int g = Math.round(Color.green(from) + (Color.green(to) - Color.green(from)) * c);
        int b = Math.round(Color.blue(from) + (Color.blue(to) - Color.blue(from)) * c);
        return Color.argb(a, r, g, b);
    }

    static int dp(Context ctx, float dp) {
        return Math.round(TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, dp, ctx.getResources().getDisplayMetrics()));
    }

    static GradientDrawable roundRect(int fillColor, float radiusPx) {
        GradientDrawable d = new GradientDrawable();
        d.setShape(GradientDrawable.RECTANGLE);
        d.setColor(fillColor);
        d.setCornerRadius(radiusPx);
        return d;
    }

    static RippleDrawable ripple(int rippleColor, Drawable content, float radiusPx) {
        GradientDrawable mask = roundRect(Color.WHITE, radiusPx);
        return new RippleDrawable(ColorStateList.valueOf(rippleColor), content, mask);
    }
}
