package com.aklyk.repadomac.android;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PointF;
import android.graphics.Rect;
import android.graphics.RectF;
import android.os.Handler;
import android.os.Looper;
import android.view.PixelCopy;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.animation.DecelerateInterpolator;
import android.widget.FrameLayout;
import java.nio.ByteBuffer;

/** Source geometry and Android's video surface share a single transform. */
final class VideoViewport extends FrameLayout {
    private final SurfaceView surface;
    private final View mask;
    private final RectF zoom = new RectF(0, 0, 1, 1);
    private final RectF encoded = new RectF(0, 0, 1, 1);
    private final RectF viewport = new RectF();
    private final Rect snapshotSource = new Rect();
    private final Paint snapshotPaint = new Paint(Paint.FILTER_BITMAP_FLAG);
    private int frameWidth = 4;
    private int frameHeight = 3;
    private float lift;
    private float targetLift;
    private ValueAnimator liftAnimation;
    private Bitmap fullPicture;
    private int snapshotRevision;
    private boolean holdSnapshot;
    private boolean streamVisible;
    private long expectedRegion;
    private Runnable deferredSharpZoom;
    private final Runnable finishTransition = this::finishSnapshotTransition;

    private void finishSnapshotTransition() {
        if (expectedRegion != 0 && isZoomed()) {
            holdSnapshot = false;
            expectedRegion = 0;
            mask.invalidate();
            return;
        }
        Runnable deferred = deferredSharpZoom;
        clearSnapshot();
        if (deferred != null && isZoomed()) rememberFullPicture(deferred);
    }

    VideoViewport(Context context) {
        super(context);
        surface = new SurfaceView(context);
        surface.setPivotX(0);
        surface.setPivotY(0);
        addView(surface, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));
        mask = new View(context) {
            @Override protected void onDraw(Canvas canvas) {
                if (!streamVisible) {
                    canvas.drawColor(Color.BLACK);
                    return;
                }
                canvas.save();
                canvas.clipOutRect(viewport);
                canvas.drawColor(Color.BLACK);
                canvas.restore();
                if (holdSnapshot && fullPicture != null) {
                    int width = fullPicture.getWidth(), height = fullPicture.getHeight();
                    snapshotSource.set(Math.round(zoom.left * width), Math.round(zoom.top * height),
                        Math.round(zoom.right * width), Math.round(zoom.bottom * height));
                    canvas.drawBitmap(fullPicture, snapshotSource, viewport, snapshotPaint);
                }
            }
        };
        mask.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        addView(mask, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));
    }

    SurfaceHolder holder() { return surface.getHolder(); }

    void setStreamVisible(boolean visible) {
        if (streamVisible == visible) return;
        streamVisible = visible;
        mask.invalidate();
    }

    void setFormat(int width, int height) {
        frameWidth = width;
        frameHeight = height;
        updateTransform();
    }

    void setEncodedRegion(long wire) {
        RectF region = decode(wire);
        if (encoded.equals(region)) return;
        encoded.set(region);
        updateTransform();
        if (wire == expectedRegion && (holdSnapshot || deferredSharpZoom != null)) {
            endTransitionAfter(150);
        } else if (holdSnapshot && expectedRegion == 0) {
            endTransitionAfter(1_500);
        }
    }

    void setZoom(RectF region) {
        if (region == null) {
            boolean wasZoomed = isZoomed();
            deferredSharpZoom = null;
            expectedRegion = 0;
            zoom.set(0, 0, 1, 1);
            if (wasZoomed && fullPicture != null) {
                holdSnapshot = true;
                // A cropped picture can still arrive after sending the reset.
                endTransitionAfter(isCropped() ? 1_500 : 350);
            } else if (wasZoomed) clearSnapshot();
        } else {
            zoom.set(region);
        }
        updateTransform();
    }

    boolean isZoomed() { return zoom.width() < 1 || zoom.height() < 1; }
    private boolean isCropped() { return encoded.width() < 1 || encoded.height() < 1; }

    void rememberFullPicture(Runnable ready) {
        if (isCropped() || holdSnapshot) {
            deferredSharpZoom = ready;
            return;
        }
        if (frameWidth < 64 || frameHeight < 64 || !holder().getSurface().isValid()) return;
        int revision = ++snapshotRevision;
        Bitmap picture = Bitmap.createBitmap(frameWidth, frameHeight, Bitmap.Config.ARGB_8888);
        try {
            PixelCopy.request(surface, picture, result -> {
                if (revision != snapshotRevision || result != PixelCopy.SUCCESS || !isZoomed()) {
                    picture.recycle();
                    return;
                }
                fullPicture = picture;
                // The new buffer and its geometry reach the SurfaceView
                // separately. Show the local crop until they agree.
                holdSnapshot = true;
                expectedRegion = ByteBuffer.wrap(encode(zoom)).getLong();
                endTransitionAfter(1_500);
                mask.invalidate();
                ready.run();
            }, new Handler(Looper.getMainLooper()));
        } catch (IllegalArgumentException sourceClosed) {
            picture.recycle();
        }
    }

    void clearSnapshot() {
        snapshotRevision++;
        removeCallbacks(finishTransition);
        deferredSharpZoom = null;
        holdSnapshot = false;
        expectedRegion = 0;
        if (fullPicture == null) return;
        fullPicture = null;
        mask.invalidate();
    }

    private void endTransitionAfter(int milliseconds) {
        removeCallbacks(finishTransition);
        postDelayed(finishTransition, milliseconds);
    }

    float scrollScale() {
        return isZoomed() && viewport.width() > 0
            ? Math.min(1, Math.min(getWidth(), getHeight() * frameWidth / (float) frameHeight)
                * zoom.width() / viewport.width())
            : 1;
    }

    RectF visiblePicture() {
        RectF visible = new RectF(viewport);
        if (!visible.intersect(0, 0, getWidth(), getHeight())) visible.setEmpty();
        return visible;
    }

    boolean containsPicture(float x, float y) {
        return streamVisible && viewport.contains(x, y);
    }

    PointF sourcePoint(float x, float y) {
        float u = bound((x - viewport.left) / Math.max(1, viewport.width() - 1));
        float v = bound((y - viewport.top) / Math.max(1, viewport.height() - 1));
        return new PointF(zoom.left + zoom.width() * u, zoom.top + zoom.height() * v);
    }

    RectF projectAtRest(RectF source) {
        float sx = viewport.width() / zoom.width(), sy = viewport.height() / zoom.height();
        return new RectF(viewport.left + (source.left - zoom.left) * sx,
            viewport.top + lift + (source.top - zoom.top) * sy,
            viewport.left + (source.right - zoom.left) * sx,
            viewport.top + lift + (source.bottom - zoom.top) * sy);
    }

    void moveUp(float amount, boolean animated) {
        amount = Math.max(0, amount);
        if (liftAnimation != null) {
            if (animated && liftAnimation.isRunning() && targetLift == amount) return;
            liftAnimation.cancel();
        }
        targetLift = amount;
        if (!animated || Math.abs(amount - lift) < 1) {
            lift = amount;
            updateTransform();
            return;
        }
        liftAnimation = ValueAnimator.ofFloat(lift, amount);
        liftAnimation.setDuration(190);
        liftAnimation.setInterpolator(new DecelerateInterpolator());
        liftAnimation.addUpdateListener(animation -> {
            lift = (float) animation.getAnimatedValue();
            updateTransform();
        });
        liftAnimation.start();
    }

    @Override protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
        super.onSizeChanged(width, height, oldWidth, oldHeight);
        updateTransform();
    }

    private void updateTransform() {
        int width = getWidth(), height = getHeight();
        if (width <= 0 || height <= 0 || zoom.isEmpty()) return;
        float sourceWidth = frameWidth * zoom.width(), sourceHeight = frameHeight * zoom.height();
        float scale = Math.min(width / sourceWidth, height / sourceHeight);
        float pictureWidth = scale * sourceWidth, pictureHeight = scale * sourceHeight;
        float x = (width - pictureWidth) / 2, y = (height - pictureHeight) / 2 - lift;
        viewport.set(x, y, x + pictureWidth, y + pictureHeight);
        float unitsX = pictureWidth / zoom.width(), unitsY = pictureHeight / zoom.height();
        surface.setScaleX(encoded.width() * unitsX / width);
        surface.setScaleY(encoded.height() * unitsY / height);
        surface.setTranslationX(x + (encoded.left - zoom.left) * unitsX);
        surface.setTranslationY(y + (encoded.top - zoom.top) * unitsY);
        mask.invalidate();
    }

    static byte[] encode(RectF region) {
        return ByteBuffer.allocate(8).putShort(wire(region.left)).putShort(wire(region.top))
            .putShort(wire(region.right)).putShort(wire(region.bottom)).array();
    }

    static short wire(float value) { return (short) Math.round(65535 * bound(value)); }

    private static RectF decode(long wire) {
        float left = ((wire >>> 48) & 65535) / 65535f;
        float top = ((wire >>> 32) & 65535) / 65535f;
        float right = ((wire >>> 16) & 65535) / 65535f;
        float bottom = (wire & 65535) / 65535f;
        return right > left && bottom > top ? new RectF(left, top, right, bottom) : new RectF(0, 0, 1, 1);
    }

    private static float bound(float value) { return Math.max(0, Math.min(1, value)); }
}
