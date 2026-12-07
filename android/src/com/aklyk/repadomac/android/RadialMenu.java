package com.aklyk.repadomac.android;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.view.MotionEvent;
import android.view.View;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

final class RadialMenu extends View {
    enum Action { KEYBOARD, EXTRA_KEYS, DISPLAYS, ZOOM, SETTINGS, CONNECTION }

    interface Delegate {
        boolean ready();
        boolean zoomed();
        boolean disconnected();
        List<TabletFeatures.Display> displays();
        int selectedDisplay();
        void opened();
        void choose(Action action, int displayId);
    }

    interface Dispatch { boolean event(MotionEvent event); }

    private static final float INNER = 51, OUTER = 149;
    private static final float DISPLAY_INNER = 154, DISPLAY_OUTER = 292;
    private static final float DISPLAY_START = -30, DISPLAY_END = 5;
    private final Delegate delegate;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path path = new Path();
    private final RectF arc = new RectF();
    private final float density;
    private final List<Action> actions = new ArrayList<>();
    private List<TabletFeatures.Display> choices = Collections.emptyList();
    private MotionEvent down;
    private Dispatch pendingDispatch;
    private final Runnable timeout = () -> forwardDown();
    private boolean open, left, ownsSequence;
    private boolean offersDisplaySwitch;
    private boolean displayBridge;
    private float cy;
    private int selected = -1, displaySelected = -1;

    RadialMenu(Context context, Delegate delegate) {
        super(context);
        this.delegate = delegate;
        density = getResources().getDisplayMetrics().density;
        setVisibility(INVISIBLE);
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    boolean handle(MotionEvent event, Dispatch dispatch, int lowerEdge) {
        int type = event.getActionMasked();
        if (type == MotionEvent.ACTION_DOWN) {
            cancel();
            ownsSequence = false;
            float edge = 18 * density;
            if (event.getX() > edge && event.getX() < getWidth() - edge) return dispatch.event(event);
            down = MotionEvent.obtain(event);
            pendingDispatch = dispatch;
            postDelayed(timeout, 160);
            return true;
        }
        if (down != null) {
            if (type == MotionEvent.ACTION_MOVE) {
                boolean fromLeft = down.getX() <= getWidth() / 2f;
                float inward = (event.getX() - down.getX()) * (fromLeft ? 1 : -1);
                float vertical = Math.abs(event.getY() - down.getY());
                if (inward >= 12 * density && inward >= vertical * .66f) {
                    show(fromLeft, down.getY(), lowerEdge);
                    ownsSequence = true;
                    clearDown();
                    highlight(event.getX(), event.getY());
                    return true;
                }
                if (vertical < 12 * density && inward > -12 * density) return true;
            }
            if (type == MotionEvent.ACTION_CANCEL) {
                clearDown();
                return true;
            }
            forwardDown();
            return dispatch.event(event);
        }
        if (!open) {
            if (!ownsSequence) return dispatch.event(event);
            if (type == MotionEvent.ACTION_UP || type == MotionEvent.ACTION_CANCEL) ownsSequence = false;
            return true;
        }
        if (type == MotionEvent.ACTION_CANCEL || type == MotionEvent.ACTION_POINTER_DOWN) {
            cancel();
        } else if (type == MotionEvent.ACTION_MOVE || type == MotionEvent.ACTION_UP) {
            highlight(event.getX(), event.getY());
            if (type == MotionEvent.ACTION_UP) {
                Action action = selected < 0 || displayBridge ? null : actions.get(selected);
                int id = displaySelected < 0 ? 0 : choices.get(displaySelected).id;
                cancel();
                ownsSequence = false;
                if (action != null && isEnabled(action)) delegate.choose(action, id);
            }
        }
        return true;
    }

    void cancel() {
        clearDown();
        if (!open) return;
        open = false;
        displayBridge = false;
        selected = displaySelected = -1;
        setVisibility(INVISIBLE);
    }

    boolean visible() { return open; }

    private void forwardDown() {
        if (down == null) return;
        MotionEvent held = down;
        Dispatch dispatch = pendingDispatch;
        down = null;
        pendingDispatch = null;
        removeCallbacks(timeout);
        dispatch.event(held);
        held.recycle();
    }

    private void clearDown() {
        removeCallbacks(timeout);
        if (down != null) down.recycle();
        down = null;
        pendingDispatch = null;
    }

    private void show(boolean fromLeft, float y, int lowerEdge) {
        left = fromLeft;
        float margin = (OUTER + 5) * density;
        cy = lowerEdge < 2 * margin ? lowerEdge / 2f : Math.max(margin, Math.min(lowerEdge - margin, y));
        actions.clear();
        choices = Collections.emptyList();
        List<TabletFeatures.Display> displays = delegate.displays();
        if (!displays.isEmpty()) offersDisplaySwitch = displays.size() > 1;
        actions.add(Action.KEYBOARD);
        actions.add(Action.EXTRA_KEYS);
        if (offersDisplaySwitch) {
            actions.add(Action.DISPLAYS);
            int physical = 0;
            for (TabletFeatures.Display display : displays) if (!display.extended) physical++;
            if (delegate.ready() && (physical > 1 || displays.size() > 2)) choices = displays;
        }
        actions.add(Action.ZOOM);
        actions.add(Action.SETTINGS);
        actions.add(Action.CONNECTION);
        open = true;
        setVisibility(VISIBLE);
        delegate.opened();
    }

    private boolean isEnabled(Action action) {
        return delegate.ready() || action == Action.SETTINGS || action == Action.CONNECTION;
    }

    private void highlight(float x, float y) {
        float dx = (left ? x : getWidth() - x) / density;
        float dy = (y - cy) / density;
        float distance = (float) Math.hypot(dx, dy);
        float angle = (float) Math.toDegrees(Math.atan2(dy, dx));
        int displayAction = actions.indexOf(Action.DISPLAYS);
        int target = dx >= 20 && distance >= INNER && angle >= -90 && angle < 90
            ? Math.min(actions.size() - 1, (int) ((angle + 90) * actions.size() / 180)) : -1;
        int submenu = -1;
        displayBridge = false;
        if (!choices.isEmpty() && (target == displayAction || selected == displayAction)) {
            boolean visibleDisplaySector = target == displayAction && distance <= OUTER;
            if (distance >= DISPLAY_INNER && distance <= DISPLAY_OUTER && angle >= DISPLAY_START && angle < DISPLAY_END) {
                submenu = Math.min(choices.size() - 1,
                    (int) ((angle - DISPLAY_START) * choices.size() / (DISPLAY_END - DISPLAY_START)));
                target = displayAction;
            } else if (!visibleDisplaySector && distance >= OUTER - 24 && distance < DISPLAY_INNER
                    && angle >= DISPLAY_START - 8 && angle < DISPLAY_END + 8) {
                // Keep the arc visible while the finger crosses the space between the two rings.
                displayBridge = true;
                target = displayAction;
            } else if (!visibleDisplaySector && target == displayAction) {
                target = -1;
            }
        }
        if (target >= 0 && !isEnabled(actions.get(target))) target = -1;
        if (target != selected || submenu != displaySelected) {
            selected = target;
            displaySelected = submenu;
            invalidate();
        }
    }

    @Override protected void onDraw(Canvas canvas) {
        if (!open) return;
        canvas.save();
        canvas.translate(left ? 0 : getWidth(), cy);
        canvas.scale(density, density);
        float step = 180f / actions.size();
        for (int i = 0; i < actions.size(); i++) {
            float start = -90 + i * step;
            wedge(canvas, INNER, OUTER, start + .7f, start + step - .7f, i == selected);
            float radians = (float) Math.toRadians(start + step / 2);
            float x = side((float) Math.cos(radians) * 112);
            float y = (float) Math.sin(radians) * 112;
            Action action = actions.get(i);
            if (action == Action.DISPLAYS) {
                icon(canvas, action, x, y - 7);
                label(canvas, displayTitle(), x, y + 13, 11, isEnabled(action) ? Color.WHITE : 0xff898b92);
            } else {
                icon(canvas, action, x, y);
            }
        }
        if (selected >= 0 && actions.get(selected) == Action.DISPLAYS && !choices.isEmpty()) {
            float stepChoice = (DISPLAY_END - DISPLAY_START) / choices.size();
            for (int i = 0; i < choices.size(); i++) {
                float start = DISPLAY_START + i * stepChoice;
                wedge(canvas, DISPLAY_INNER, DISPLAY_OUTER, start + .4f, start + stepChoice - .4f, i == displaySelected);
                float radians = (float) Math.toRadians(start + stepChoice / 2);
                TabletFeatures.Display choice = choices.get(i);
                String caption = choice.name.length() > 16 ? choice.name.substring(0, 15) + "…" : choice.name;
                label(canvas, (choice.extended ? "" : (i + 1) + "  ") + caption,
                    side((float) Math.cos(radians) * 223), (float) Math.sin(radians) * 223, 11, Color.WHITE);
            }
        }
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(0xe6191919);
        canvas.drawCircle(0, 0, 23, paint);
        canvas.restore();
    }

    private String displayTitle() {
        if (!choices.isEmpty()) return "Displays";
        for (TabletFeatures.Display choice : delegate.displays()) {
            if (choice.id != delegate.selectedDisplay()) return choice.extended ? "Virtual" : "Mac";
        }
        return "Displays";
    }

    private float side(float x) { return left ? x : -x; }

    private void wedge(Canvas canvas, float inner, float outer, float start, float end, boolean highlighted) {
        canvas.save();
        canvas.scale(left ? 1 : -1, 1);
        path.reset();
        arc.set(-outer, -outer, outer, outer);
        path.arcTo(arc, start, end - start, true);
        arc.set(-inner, -inner, inner, inner);
        path.arcTo(arc, end, start - end, false);
        path.close();
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(highlighted ? 0xfa276bc7 : 0xeb191919);
        canvas.drawPath(path, paint);
        canvas.restore();
    }

    private void label(Canvas canvas, String text, float x, float y, float size, int color) {
        paint.setStyle(Paint.Style.FILL);
        paint.setTextSize(size);
        paint.setTextAlign(Paint.Align.CENTER);
        paint.setColor(color);
        canvas.drawText(text, x, y - (paint.ascent() + paint.descent()) / 2, paint);
    }

    private void icon(Canvas canvas, Action action, float x, float y) {
        canvas.save();
        canvas.translate(x, y);
        int color = isEnabled(action) ? Color.WHITE : 0xff898b92;
        paint.setColor(color);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(1.8f);
        paint.setStrokeCap(Paint.Cap.ROUND);
        switch (action) {
            case KEYBOARD:
                canvas.drawRoundRect(-13, -8, 13, 8, 2, 2, paint);
                for (int column = -8; column <= 8; column += 4) canvas.drawPoint(column, -3, paint);
                canvas.drawLine(-6, 3, 6, 3, paint);
                break;
            case EXTRA_KEYS:
                canvas.drawRoundRect(-12, -6, -2, 6, 1, 1, paint);
                canvas.drawRoundRect(2, -6, 12, 6, 1, 1, paint);
                break;
            case DISPLAYS:
                canvas.drawRoundRect(-12, -9, 12, 6, 2, 2, paint);
                canvas.drawLine(0, 6, 0, 10, paint);
                canvas.drawLine(-5, 10, 5, 10, paint);
                break;
            case ZOOM:
                canvas.drawCircle(-2, -2, 7.5f, paint);
                canvas.drawLine(4, 4, 10, 10, paint);
                canvas.drawLine(-6, -2, 2, -2, paint);
                if (!delegate.zoomed()) canvas.drawLine(-2, -6, -2, 2, paint);
                break;
            case SETTINGS:
                label(canvas, "⚙", 0, 0, 25, color);
                break;
            case CONNECTION:
                if (delegate.disconnected()) {
                    canvas.drawLine(-4, -7, 5, 0, paint);
                    canvas.drawLine(5, 0, -4, 7, paint);
                    canvas.drawLine(-4, 7, -4, -7, paint);
                } else {
                    canvas.drawArc(-9, -9, 9, 9, -55, 290, false, paint);
                    canvas.drawLine(0, -11, 0, -2, paint);
                }
                break;
            default:
                break;
        }
        canvas.restore();
    }
}
