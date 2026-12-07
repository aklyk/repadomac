package com.aklyk.repadomac.android;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.MotionEvent;
import android.view.View;

final class RegionSelector extends View {
    interface Result { void selection(RegionSelector source, RectF region); }

    private final RectF bounds;
    private final RectF selection = new RectF();
    private final Paint stroke = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Result result;
    private final float minimum;
    private float startX, startY;
    private boolean finished;

    RegionSelector(Context context, RectF bounds, Result result) {
        super(context);
        this.bounds = bounds;
        this.result = result;
        float density = getResources().getDisplayMetrics().density;
        minimum = 22 * density;
        stroke.setColor(0xff65dbea);
        stroke.setStyle(Paint.Style.STROKE);
        stroke.setStrokeWidth(1.5f * density);
        setContentDescription("Select a region to zoom");
    }

    @Override protected void onDraw(Canvas canvas) {
        canvas.save();
        if (!selection.isEmpty()) canvas.clipOutRect(selection);
        canvas.drawColor(0x76000000);
        canvas.restore();
        if (!selection.isEmpty()) canvas.drawRect(selection, stroke);
    }

    @Override public boolean onTouchEvent(MotionEvent event) {
        if (finished) return true;
        float x = Math.max(bounds.left, Math.min(bounds.right, event.getX()));
        float y = Math.max(bounds.top, Math.min(bounds.bottom, event.getY()));
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
                if (!bounds.contains(event.getX(), event.getY())) {
                    finish(null);
                    return true;
                }
                startX = x;
                startY = y;
                return true;
            case MotionEvent.ACTION_MOVE:
            case MotionEvent.ACTION_UP:
                selection.set(Math.min(startX, x), Math.min(startY, y), Math.max(startX, x), Math.max(startY, y));
                invalidate();
                if (event.getActionMasked() == MotionEvent.ACTION_UP) {
                    finish(selection.width() >= minimum && selection.height() >= minimum ? new RectF(selection) : null);
                }
                return true;
            case MotionEvent.ACTION_CANCEL:
            case MotionEvent.ACTION_POINTER_DOWN:
                finish(null);
                return true;
            default:
                return true;
        }
    }

    private void finish(RectF region) {
        finished = true;
        // Removing the touch target can dispatch another cancellation on Android 9.
        post(() -> result.selection(this, region));
    }
}
