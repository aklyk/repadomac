package com.aklyk.repadomac.android;

import android.app.Activity;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.graphics.PointF;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.nio.ByteBuffer;

final class RemoteKeyboardOverlay {
    private static final String LINKED = "extraKeysWithKeyboard";
    private static final String[] LABELS = {"⌘", "⌥", "⌃", "⇧", "Esc", "Tab", "←", "↑", "↓", "→"};
    private static final String[] NAMES = {"Command", "Option", "Control", "Shift", "Escape", "Tab",
        "Left arrow", "Up arrow", "Down arrow", "Right arrow"};
    private static final int[] ACTIONS = {1, 2, 4, 8, 53, 48, 123, 126, 125, 124};
    private final FrameLayout content;
    private final VideoViewport viewport;
    private final RemoteInputView input;
    private final RemoteInputView.Sender sender;
    private final SharedPreferences preferences;
    private final LinearLayout panel;
    private final TextView[] modifierButtons = new TextView[4];
    private final int keyHeight;
    private final int margin;
    private final Rect visibleWindow = new Rect();
    private final int[] screenOrigin = new int[2];
    private boolean connected;
    private boolean extended;
    private boolean keyboardRequested;
    private boolean keyboardVisible;
    private boolean manualKeyboard;
    private PointF lastTap;
    private RectF field;
    private int request;
    private int modifiers;
    private final Runnable refreshFocus = () -> requestFocus(false, false);

    RemoteKeyboardOverlay(Activity activity, FrameLayout content, VideoViewport viewport, RemoteInputView input,
                          SharedPreferences preferences, RemoteInputView.Sender sender) {
        this.content = content;
        this.viewport = viewport;
        this.input = input;
        this.preferences = preferences;
        this.sender = sender;
        float density = activity.getResources().getDisplayMetrics().density;
        keyHeight = (int) (44 * density);
        margin = (int) (7 * density);
        panel = new LinearLayout(activity);
        panel.setBackground(keyBackground(0xf221242b));
        for (int i = 0; i < LABELS.length; i++) {
            int action = ACTIONS[i];
            boolean modifier = i < modifierButtons.length;
            TextView key = new TextView(activity);
            key.setText(LABELS[i]);
            key.setContentDescription(NAMES[i]);
            key.setTextColor(Color.WHITE);
            key.setGravity(Gravity.CENTER);
            key.setPadding(margin, 0, margin, 0);
            key.setMinWidth((int) (44 * density));
            if (modifier) modifierButtons[i] = key;
            key.setOnClickListener(v -> {
                if (modifier) setModifiers(modifiers ^ action);
                else input.extraKey(action);
            });
            panel.addView(key, new LinearLayout.LayoutParams(-2, keyHeight));
        }
        content.addView(panel, new FrameLayout.LayoutParams(-2, keyHeight, Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL));
        panel.setVisibility(View.GONE);
        content.getViewTreeObserver().addOnGlobalLayoutListener(this::layout);
    }

    boolean linked() { return preferences.getBoolean(LINKED, true); }

    void setLinked(boolean linked) {
        preferences.edit().putBoolean(LINKED, linked).apply();
        if (linked) setPanelVisible(keyboardVisible);
    }

    void capabilities(boolean ready, boolean extended) {
        if (!ready && connected) reset();
        connected = ready;
        this.extended = extended;
    }

    void tapped(PointF source) {
        lastTap = source;
        if (manualKeyboard && keyboardVisible) {
            field = fallback();
            layout();
        }
        requestFocus(!keyboardRequested, false);
    }

    void typed() {
        if (!keyboardRequested || !extended) return;
        content.removeCallbacks(refreshFocus);
        content.postDelayed(refreshFocus, 120);
    }

    void toggle() {
        if (!connected) return;
        if (keyboardRequested) {
            dismiss();
        } else {
            manualKeyboard = true;
            field = fallback();
            open();
            requestFocus(false, lastTap == null);
        }
    }

    void toggleExtraKeys() {
        if (connected) setPanelVisible(panel.getVisibility() != View.VISIBLE);
    }

    void dismiss() {
        keyboardRequested = false;
        keyboardVisible = false;
        manualKeyboard = false;
        request++;
        field = null;
        content.removeCallbacks(refreshFocus);
        input.hideKeyboard();
        if (linked()) setPanelVisible(false);
        viewport.moveUp(0, true);
    }

    void reset() {
        dismiss();
        setPanelVisible(false);
        lastTap = null;
    }

    void receiveFocus(byte[] data) {
        if (!connected || data.length != 4 && data.length != 5 && data.length != 9 && data.length != 13) return;
        ByteBuffer fields = ByteBuffer.wrap(data);
        if (fields.getInt() != request) return;
        int state = data.length == 4 ? 1 : fields.get() & 255;
        if (state == 1) {
            if (data.length == 13) {
                float left = fraction(fields), top = fraction(fields), right = fraction(fields), bottom = fraction(fields);
                field = new RectF(left, top, Math.max(right, left), Math.max(bottom, top));
            } else field = fallback();
            if (!keyboardRequested) {
                manualKeyboard = false;
                open();
            }
        } else if (keyboardRequested) {
            if (state == 3 && data.length == 9 && manualKeyboard && lastTap == null) {
                float x = fraction(fields), y = fraction(fields);
                field = new RectF(x, y, x, y);
            } else field = manualKeyboard || state == 2 ? fallback() : null;
        }
        layout();
    }

    private void open() {
        keyboardRequested = true;
        input.showKeyboard();
    }

    private void requestFocus(boolean requireHit, boolean pointer) {
        if (!connected || !extended && !requireHit) return;
        ByteBuffer message = ByteBuffer.allocate(extended ? 9 : 8).putInt(++request);
        if (lastTap == null) message.putShort((short) 0).putShort((short) 0);
        else message.putShort(VideoViewport.wire(lastTap.x)).putShort(VideoViewport.wire(lastTap.y));
        if (extended) message.put((byte) ((requireHit ? 1 : 0) | (lastTap == null ? 0 : 2) | (pointer ? 4 : 0)));
        sender.send('f', message.array());
    }

    private RectF fallback() {
        return lastTap == null ? null : new RectF(lastTap.x, lastTap.y, lastTap.x, lastTap.y);
    }

    private void setModifiers(int flags) {
        modifiers = flags;
        input.setLatchedModifiers(flags);
        for (int i = 0; i < modifierButtons.length; i++) {
            boolean selected = (flags & ACTIONS[i]) != 0;
            modifierButtons[i].setSelected(selected);
            modifierButtons[i].setBackground(selected ? keyBackground(0xff234575) : null);
        }
    }

    private GradientDrawable keyBackground(int color) {
        GradientDrawable background = new GradientDrawable();
        background.setColor(color);
        background.setCornerRadius(margin);
        return background;
    }

    private void setPanelVisible(boolean show) {
        panel.setVisibility(show ? View.VISIBLE : View.GONE);
        if (!show) setModifiers(0);
        layout();
    }

    void layout() {
        int height = content.getHeight();
        if (height <= 0) return;
        int keyboardTop = visibleBottom();
        boolean shown = keyboardRequested && input.hasFocus() && height - keyboardTop > keyHeight;
        if (shown != keyboardVisible) {
            keyboardVisible = shown;
            if (!shown) {
                keyboardRequested = manualKeyboard = false;
                request++;
                field = null;
            }
            if (linked()) setPanelVisible(shown);
        }
        FrameLayout.LayoutParams placement = (FrameLayout.LayoutParams) panel.getLayoutParams();
        int bottomMargin = (shown ? height - keyboardTop : 0) + margin;
        if (placement.bottomMargin != bottomMargin) {
            placement.bottomMargin = bottomMargin;
            panel.setLayoutParams(placement);
        }
        float lift = 0;
        if (shown && field != null) {
            RectF projected = viewport.projectAtRest(field);
            if (projected.isEmpty()) projected.inset(-margin, -2f * margin);
            float occlusion = keyboardTop;
            if (panel.getVisibility() == View.VISIBLE && projected.left < panel.getRight() && projected.right > panel.getLeft()) {
                occlusion -= keyHeight + margin;
            }
            lift = Math.max(0, projected.bottom + margin - occlusion);
        }
        viewport.moveUp(lift, true);
    }

    int visibleBottom() {
        int height = content.getHeight();
        content.getWindowVisibleDisplayFrame(visibleWindow);
        content.getLocationOnScreen(screenOrigin);
        int bottom = Math.min(height, visibleWindow.bottom - screenOrigin[1]);
        if (content.getParent() instanceof View) bottom = Math.min(bottom, ((View) content.getParent()).getHeight());
        WindowInsets insets = content.getRootWindowInsets();
        if (insets != null && insets.getSystemWindowInsetBottom() > insets.getStableInsetBottom()) {
            bottom = Math.min(bottom, height - insets.getSystemWindowInsetBottom());
        }
        return Math.max(0, bottom);
    }

    private static float fraction(ByteBuffer value) { return (value.getShort() & 65535) / 65535f; }
}
