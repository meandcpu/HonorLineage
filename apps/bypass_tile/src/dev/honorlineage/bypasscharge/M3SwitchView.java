package dev.honorlineage.bypasscharge;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.View;
import android.view.animation.DecelerateInterpolator;

final class M3SwitchView extends View {
    private static final float WIDTH_DP = 52f;
    private static final float HEIGHT_DP = 32f;
    private static final float STROKE_DP = 2f;
    private static final float THUMB_OFF_R_DP = 8f;
    private static final float THUMB_ON_R_DP = 12f;

    private final M3Colors colors;
    private final Paint trackPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint thumbPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF trackRect = new RectF();
    private final float density;

    private boolean checked;
    private float progress;
    private ValueAnimator animator;

    M3SwitchView(Context ctx, M3Colors colors) {
        super(ctx);
        this.colors = colors;
        this.density = ctx.getResources().getDisplayMetrics().density;
        strokePaint.setStyle(Paint.Style.STROKE);
        strokePaint.setStrokeWidth(STROKE_DP * density);
        trackPaint.setStyle(Paint.Style.FILL);
        thumbPaint.setStyle(Paint.Style.FILL);
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    boolean isChecked() {
        return checked;
    }

    void setChecked(boolean checked, boolean animate) {
        if (this.checked == checked && (!animate || animator == null)) {
            if (!animate) {
                progress = checked ? 1f : 0f;
                invalidate();
            }
            return;
        }
        this.checked = checked;
        if (animator != null) {
            animator.cancel();
            animator = null;
        }
        float target = checked ? 1f : 0f;
        if (!animate) {
            progress = target;
            invalidate();
            return;
        }
        animator = ValueAnimator.ofFloat(progress, target);
        animator.setDuration(150L);
        animator.setInterpolator(new DecelerateInterpolator(1.6f));
        animator.addUpdateListener(anim -> {
            progress = (float) anim.getAnimatedValue();
            invalidate();
        });
        animator.start();
    }

    @Override
    protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
        int w = Math.round(WIDTH_DP * density);
        int h = Math.round(HEIGHT_DP * density);
        setMeasuredDimension(resolveSize(w, widthMeasureSpec), resolveSize(h, heightMeasureSpec));
    }

    @Override
    public void setEnabled(boolean enabled) {
        super.setEnabled(enabled);
        setAlpha(enabled ? 1f : 0.38f);
    }

    @Override
    protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        float w = getWidth();
        float h = getHeight();
        float trackW = WIDTH_DP * density;
        float trackH = HEIGHT_DP * density;
        float left = (w - trackW) * 0.5f;
        float top = (h - trackH) * 0.5f;
        float halfStroke = (STROKE_DP * density) * 0.5f;
        float radius = trackH * 0.5f;

        trackRect.set(left, top, left + trackW, top + trackH);
        int trackColor = M3Colors.blend(colors.surfaceContainerHighest, colors.primary, progress);
        trackPaint.setColor(trackColor);
        canvas.drawRoundRect(trackRect, radius, radius, trackPaint);

        if (progress < 0.99f) {
            int strokeColor = M3Colors.withAlpha(colors.outline, 1f - progress);
            strokePaint.setColor(strokeColor);
            trackRect.inset(halfStroke, halfStroke);
            canvas.drawRoundRect(trackRect, radius - halfStroke, radius - halfStroke, strokePaint);
        }

        float thumbR = (THUMB_OFF_R_DP + (THUMB_ON_R_DP - THUMB_OFF_R_DP) * progress) * density;
        float minCx = left + trackH * 0.5f;
        float maxCx = left + trackW - trackH * 0.5f;
        float cx = minCx + (maxCx - minCx) * progress;
        float cy = top + trackH * 0.5f;
        int thumbColor = M3Colors.blend(colors.outline, colors.onPrimary, progress);
        thumbPaint.setColor(thumbColor);
        canvas.drawCircle(cx, cy, thumbR, thumbPaint);
    }

    @Override
    protected void onDetachedFromWindow() {
        if (animator != null) {
            animator.cancel();
            animator = null;
        }
        super.onDetachedFromWindow();
    }
}
