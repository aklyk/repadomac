package com.aklyk.repadomac.android;

import android.content.Context;
import android.graphics.PointF;
import android.icu.text.BreakIterator;
import android.text.InputType;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

final class RemoteInputView extends View {
    interface Sender {
        void send(int kind, byte[] payload);
    }

    interface Callbacks {
        void tapped(PointF source);
        void typed();
        void systemGesture();
    }

    private enum Touch { IDLE, TAP, DRAG, MULTI, SCROLL, PINCH, IGNORE }
    private static final long FINGER_JOIN_MILLIS = 85;
    private static final float SCROLL_PER_PERCENT = .0065f;
    private static final int NO_ACTION = -1;
    private static final int RIGHT_CLICK = 5;

    private final Sender sender;
    private final VideoViewport viewport;
    private final Callbacks callbacks;
    private final int slop;
    private final float density;
    private Touch touch = Touch.IDLE;
    private boolean ready;
    private boolean phasedScroll;
    private boolean pointerModifiers;
    private boolean acceleration;
    private float sensitivity = 40 * SCROLL_PER_PERCENT;
    private int latchedModifiers;
    private KeyboardConnection keyboardConnection;
    private long multiSince, lastScrollAt;
    private boolean multiFinished;
    private boolean fingersMoved;
    private int pendingAction = NO_ACTION;
    private PointF pendingPoint;
    private float startX, startY, lastX, lastY, scrollX, scrollY;
    private float startSpread, lastSpread, pinchRemainder;
    private float scrollAnchorX, scrollAnchorY;
    private final float[] firstX = new float[4];
    private final float[] firstY = new float[4];
    private final Runnable hold = () -> {
        if (ready && touch == Touch.TAP) {
            rightClick(startX, startY);
            touch = Touch.IGNORE;
        }
    };

    RemoteInputView(Context context, VideoViewport viewport, Sender sender, Callbacks callbacks) {
        super(context);
        this.sender = sender;
        this.viewport = viewport;
        this.callbacks = callbacks;
        slop = ViewConfiguration.get(context).getScaledTouchSlop();
        density = getResources().getDisplayMetrics().density;
        setFocusable(true);
        setFocusableInTouchMode(true);
    }

    void setInputReady(boolean ready) {
        if (this.ready == ready) return;
        if (!ready) {
            finishGesture(true);
            multiFinished = true;
            pendingAction = NO_ACTION;
            pendingPoint = null;
            latchedModifiers = 0;
            hideKeyboard();
        }
        this.ready = ready;
        if (ready && hasFocus()) inputMethodManager().restartInput(this);
    }

    void setCapabilities(boolean phasedScroll, boolean pointerModifiers) {
        this.phasedScroll = phasedScroll;
        this.pointerModifiers = pointerModifiers;
    }

    void setScrollOptions(int percent, boolean acceleration) {
        sensitivity = Math.max(5, Math.min(100, percent)) * SCROLL_PER_PERCENT;
        this.acceleration = acceleration;
    }

    void setLatchedModifiers(int modifiers) {
        int flags = modifiers & 15;
        if (latchedModifiers == flags) return;
        latchedModifiers = flags;
        endComposition();
    }

    void extraKey(int code) {
        if (!ready) return;
        endComposition();
        sendKey(code, latchedModifiers);
    }

    void showKeyboard() {
        if (ready && requestFocus()) {
            InputMethodManager manager = inputMethodManager();
            if (keyboardConnection == null) manager.restartInput(this);
            manager.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT);
        }
    }

    void hideKeyboard() {
        keyboardConnection = null;
        inputMethodManager().hideSoftInputFromWindow(getWindowToken(), 0);
    }

    private InputMethodManager inputMethodManager() {
        return getContext().getSystemService(InputMethodManager.class);
    }

    private void endComposition() {
        if (keyboardConnection == null || keyboardConnection.composing.isEmpty()) return;
        // The cursor or modifiers changed outside the IME. Ignore any late edits for the old word.
        keyboardConnection = null;
        inputMethodManager().restartInput(this);
    }

    @Override public boolean onTouchEvent(MotionEvent event) {
        if (!ready) return true;
        float x = event.getX();
        float y = event.getY();
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
                requestFocus();
                finishGesture(true);
                startX = lastX = x;
                startY = lastY = y;
                multiFinished = false;
                pendingAction = NO_ACTION;
                pendingPoint = null;
                if (!viewport.containsPicture(x, y)) {
                    touch = Touch.IGNORE;
                    break;
                }
                touch = Touch.TAP;
                if ((event.getButtonState() & MotionEvent.BUTTON_SECONDARY) != 0) {
                    rightClick(x, y);
                    touch = Touch.IGNORE;
                } else postDelayed(hold, ViewConfiguration.getLongPressTimeout());
                break;
            case MotionEvent.ACTION_POINTER_DOWN:
                boolean cancelMulti = multiFinished || touch == Touch.SCROLL || touch == Touch.PINCH
                    || event.getPointerCount() > firstX.length;
                finishGesture(true);
                if (cancelMulti) {
                    multiFinished = true;
                    pendingAction = NO_ACTION;
                    pendingPoint = null;
                    touch = Touch.IGNORE;
                    break;
                }
                PointF center = centroid(event);
                startX = lastX = center.x;
                startY = lastY = center.y;
                startSpread = lastSpread = spread(event, center);
                multiSince = event.getEventTime();
                scrollX = scrollY = pinchRemainder = 0;
                fingersMoved = false;
                for (int i = 0; i < event.getPointerCount(); i++) {
                    firstX[i] = event.getX(i);
                    firstY[i] = event.getY(i);
                }
                touch = Touch.MULTI;
                break;
            case MotionEvent.ACTION_MOVE:
                if (touch == Touch.MULTI || touch == Touch.SCROLL || touch == Touch.PINCH) {
                    if (touch == Touch.MULTI) trackFingerTravel(event);
                    if (event.getPointerCount() == 2) moveTwoFingers(event);
                } else {
                    if (touch == Touch.TAP && pastSlop(x, y)) {
                        removeCallbacks(hold);
                        pointer(0, startX, startY, modifiers(event.getMetaState()) | latchedModifiers);
                        touch = Touch.DRAG;
                    }
                    if (touch == Touch.DRAG) pointer(1, x, y, 0);
                    lastX = x;
                    lastY = y;
                }
                break;
            case MotionEvent.ACTION_POINTER_UP:
                if (!multiFinished && touch == Touch.MULTI) {
                    trackFingerTravel(event);
                    pendingPoint = centroid(event);
                    pendingAction = recognize(event, pendingPoint);
                }
                multiFinished = true;
                finishGesture(false);
                touch = Touch.IGNORE;
                break;
            case MotionEvent.ACTION_UP:
                if (touch == Touch.TAP) {
                    pointer(0, x, y, modifiers(event.getMetaState()) | latchedModifiers);
                    pointer(2, x, y, 0);
                    callbacks.tapped(viewport.sourcePoint(x, y));
                    performClick();
                } else if (pendingAction == RIGHT_CLICK) {
                    rightClick(pendingPoint.x, pendingPoint.y);
                } else if (pendingAction != NO_ACTION) {
                    callbacks.systemGesture();
                    sender.send('g', point(ByteBuffer.allocate(5).put((byte) pendingAction),
                        pendingPoint.x, pendingPoint.y).array());
                }
                pendingAction = NO_ACTION;
                pendingPoint = null;
                lastX = x;
                lastY = y;
                finishGesture(false);
                break;
            case MotionEvent.ACTION_CANCEL:
                finishGesture(true);
                pendingAction = NO_ACTION;
                pendingPoint = null;
                break;
            default:
                break;
        }
        return true;
    }

    @Override public boolean performClick() {
        super.performClick();
        return true;
    }

    @Override public boolean onGenericMotionEvent(MotionEvent event) {
        if (!ready || event.getActionMasked() != MotionEvent.ACTION_SCROLL
                || !viewport.containsPicture(event.getX(), event.getY())) return super.onGenericMotionEvent(event);
        scroll(Math.round(event.getAxisValue(MotionEvent.AXIS_HSCROLL) * 24),
               Math.round(event.getAxisValue(MotionEvent.AXIS_VSCROLL) * 24), event.getX(), event.getY(), 0);
        return true;
    }

    private boolean pastSlop(float x, float y) {
        return Math.hypot(x - startX, y - startY) >= slop;
    }

    private void moveTwoFingers(MotionEvent event) {
        PointF center = centroid(event);
        float distance = spread(event, center);
        long time = event.getEventTime();
        if (touch == Touch.MULTI) {
            if (time - multiSince < FINGER_JOIN_MILLIS || !viewport.containsPicture(center.x, center.y)) return;
            float separation = Math.abs(distance - startSpread);
            double travel = Math.hypot(center.x - startX, center.y - startY);
            if (separation >= 9 * density && separation >= travel * .4 && startSpread >= 10 * density) {
                touch = Touch.PINCH;
                sendPinch(distance, center);
            } else if (travel >= 8 * density) {
                touch = Touch.SCROLL;
                scrollAnchorX = center.x;
                scrollAnchorY = center.y;
                if (phasedScroll) scroll(0, 0, center.x, center.y, 1);
            } else {
                return;
            }
        } else if (touch == Touch.SCROLL) {
            float dx = center.x - lastX, dy = center.y - lastY;
            float scale = sensitivity * viewport.scrollScale() / density;
            if (acceleration && time > lastScrollAt) {
                double speed = 1000 * Math.hypot(dx, dy) / (density * (time - lastScrollAt));
                float ramp = Math.max(0, Math.min(1, (float) (speed - 160) / 640));
                scale *= 1 + ramp * ramp * (3 - 2 * ramp);
            }
            scrollX = Math.max(-200, Math.min(200, scrollX + dx * scale));
            scrollY = Math.max(-200, Math.min(200, scrollY + dy * scale));
            int horizontal = (int) scrollX;
            int vertical = (int) scrollY;
            scrollX -= horizontal;
            scrollY -= vertical;
            if (horizontal != 0 || vertical != 0) {
                scroll(horizontal, vertical, scrollAnchorX, scrollAnchorY, phasedScroll ? 2 : 0);
            }
        } else {
            sendPinch(distance, center);
        }
        lastX = center.x;
        lastY = center.y;
        lastSpread = distance;
        lastScrollAt = time;
    }

    private void sendPinch(float distance, PointF center) {
        if (lastSpread > 0) {
            pinchRemainder += (distance / lastSpread - 1) * 120;
            int amount = Math.max(-120, Math.min(120, (int) pinchRemainder));
            if (amount != 0) {
                pinchRemainder -= amount;
                sender.send('Z', point(ByteBuffer.allocate(6).putShort((short) amount), center.x, center.y).array());
            }
        }
    }

    private void trackFingerTravel(MotionEvent event) {
        for (int i = 0; i < event.getPointerCount(); i++) {
            if (Math.hypot(event.getX(i) - firstX[i], event.getY(i) - firstY[i]) > 11 * density) {
                fingersMoved = true;
                return;
            }
        }
    }

    private int recognize(MotionEvent event, PointF center) {
        float distance = spread(event, center);
        float dx = center.x - startX, dy = center.y - startY;
        int count = event.getPointerCount();
        if (count == 2 && !fingersMoved && event.getEventTime() - multiSince < 350
                && viewport.containsPicture(center.x, center.y)) {
            return RIGHT_CLICK;
        }
        if (count == 3) {
            if (Math.abs(dx) > 55 * density && Math.abs(dx) > Math.abs(dy) * 1.3f) return dx < 0 ? 2 : 3;
            if (Math.abs(dy) > 55 * density && Math.abs(dy) > Math.abs(dx) * 1.3f) return dy < 0 ? 0 : 1;
        }
        if (count == 4 && distance > startSpread + 24 * density && distance > startSpread * 1.23f) return 4;
        return NO_ACTION;
    }

    private static PointF centroid(MotionEvent event) {
        int count = event.getPointerCount();
        float x = 0, y = 0;
        for (int i = 0; i < count; i++) {
            x += event.getX(i);
            y += event.getY(i);
        }
        return new PointF(x / count, y / count);
    }

    private static float spread(MotionEvent event, PointF center) {
        float total = 0;
        for (int i = 0; i < event.getPointerCount(); i++) {
            total += Math.hypot(event.getX(i) - center.x, event.getY(i) - center.y);
        }
        return total / event.getPointerCount();
    }

    private void finishGesture(boolean cancelled) {
        removeCallbacks(hold);
        if (touch == Touch.DRAG) pointer(2, lastX, lastY, 0);
        if (touch == Touch.SCROLL && phasedScroll) scroll(0, 0, scrollAnchorX, scrollAnchorY, cancelled ? 8 : 4);
        touch = Touch.IDLE;
    }

    private void pointer(int phase, float x, float y, int modifiers) {
        if (phase == 0) endComposition();
        if (!pointerModifiers) modifiers = 0;
        ByteBuffer data = ByteBuffer.allocate(phase == 0 && modifiers != 0 ? 6 : 5);
        data.put((byte) phase);
        point(data, x, y);
        if (data.hasRemaining()) data.put((byte) modifiers);
        sender.send('T', data.array());
    }

    private void rightClick(float x, float y) {
        endComposition();
        sender.send('R', point(ByteBuffer.allocate(4), x, y).array());
    }

    private void scroll(int h, int v, float x, float y, int phase) {
        ByteBuffer data = ByteBuffer.allocate(phase == 0 ? 8 : 9);
        data.putShort((short) h).putShort((short) v);
        point(data, x, y);
        if (phase != 0) data.put((byte) phase);
        sender.send('W', data.array());
    }

    private ByteBuffer point(ByteBuffer data, float x, float y) {
        PointF source = viewport.sourcePoint(x, y);
        return data.putShort(VideoViewport.wire(source.x)).putShort(VideoViewport.wire(source.y));
    }

    @Override public boolean onCheckIsTextEditor() { return ready; }

    @Override public InputConnection onCreateInputConnection(EditorInfo settings) {
        if (!ready) return null;
        settings.inputType = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            | InputType.TYPE_TEXT_FLAG_MULTI_LINE;
        settings.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_FLAG_NO_FULLSCREEN;
        keyboardConnection = new KeyboardConnection();
        return keyboardConnection;
    }

    private final class KeyboardConnection extends BaseInputConnection {
        private final BreakIterator previousCharacters = BreakIterator.getCharacterInstance(Locale.ROOT);
        private final BreakIterator nextCharacters = BreakIterator.getCharacterInstance(Locale.ROOT);
        private String composing = "";

        KeyboardConnection() { super(RemoteInputView.this, false); }

        private boolean current() { return ready && keyboardConnection == this; }

        private boolean shortcut() { return (latchedModifiers & 7) != 0; }

        @Override public boolean commitText(CharSequence text, int cursor) {
            if (!current()) return false;
            if (shortcut() || composing.isEmpty()) sendText(text.toString(), latchedModifiers);
            else replaceComposition(text.toString());
            composing = "";
            return true;
        }

        @Override public boolean setComposingText(CharSequence text, int cursor) {
            if (!current()) return false;
            replaceComposition(text.toString());
            return true;
        }

        @Override public boolean finishComposingText() {
            if (!current()) return false;
            if (shortcut()) sendText(composing, latchedModifiers);
            composing = "";
            return true;
        }

        private void replaceComposition(String next) {
            if (!shortcut()) {
                boolean shifted = (latchedModifiers & 8) != 0;
                String previousText = shifted ? composing.toUpperCase(Locale.ROOT) : composing;
                String nextText = shifted ? next.toUpperCase(Locale.ROOT) : next;
                // Replace whole characters when the IME edits accents or emoji.
                previousCharacters.setText(previousText);
                nextCharacters.setText(nextText);
                int common = 0;
                int previousEnd = previousCharacters.next();
                int nextEnd = nextCharacters.next();
                while (previousEnd != BreakIterator.DONE && previousEnd == nextEnd &&
                       previousText.regionMatches(common, nextText, common, previousEnd - common)) {
                    common = previousEnd;
                    previousEnd = previousCharacters.next();
                    nextEnd = nextCharacters.next();
                }
                for (; previousEnd != BreakIterator.DONE; previousEnd = previousCharacters.next()) {
                    sendKey(51, 0);
                }
                sendText(nextText.substring(common), 0);
            }
            composing = next;
        }

        @Override public boolean deleteSurroundingText(int before, int after) {
            return deleteBefore(before, false);
        }

        @Override public boolean deleteSurroundingTextInCodePoints(int before, int after) {
            return deleteBefore(before, true);
        }

        private boolean deleteBefore(int before, boolean codePoints) {
            if (!current()) return false;
            if (!composing.isEmpty() && before > 0) {
                int length = composing.length();
                int units = codePoints ? composing.codePointCount(0, length) : length;
                int count = Math.min(before, units);
                int end = codePoints ? composing.offsetByCodePoints(length, -count) : length - count;
                if (end > 0 && end < length && Character.isLowSurrogate(composing.charAt(end))) end--;
                replaceComposition(composing.substring(0, end));
                before -= count;
            }
            for (int i = 0; i < Math.min(before, 64); i++) sendKey(51, latchedModifiers);
            return true;
        }

        @Override public boolean sendKeyEvent(KeyEvent event) {
            if (!current()) return false;
            if (event.getAction() == KeyEvent.ACTION_DOWN) return forwardKey(event);
            return true;
        }
    }

    @Override public boolean onKeyDown(int code, KeyEvent event) {
        return (ready && forwardKey(event)) || super.onKeyDown(code, event);
    }

    private boolean forwardKey(KeyEvent event) {
        int mods = modifiers(event.getMetaState()) | latchedModifiers;
        int key = macKey(event.getKeyCode());
        if (key == 51 && mods == 0 && keyboardConnection != null && !keyboardConnection.composing.isEmpty()) {
            return keyboardConnection.deleteBefore(1, true);
        }
        if (key >= 0) {
            endComposition();
            sendKey(key, mods);
            return true;
        }
        int unicode = event.getUnicodeChar(event.getMetaState() & (KeyEvent.META_SHIFT_ON | KeyEvent.META_CAPS_LOCK_ON));
        if (unicode <= 0 || !Character.isValidCodePoint(unicode)) return false;
        endComposition();
        sendText(new String(Character.toChars(unicode)), mods);
        return true;
    }

    private static int macKey(int code) {
        switch (code) {
            case KeyEvent.KEYCODE_DEL: return 51;
            case KeyEvent.KEYCODE_ENTER:
            case KeyEvent.KEYCODE_NUMPAD_ENTER: return 36;
            case KeyEvent.KEYCODE_ESCAPE: return 53;
            case KeyEvent.KEYCODE_TAB: return 48;
            case KeyEvent.KEYCODE_DPAD_LEFT: return 123;
            case KeyEvent.KEYCODE_DPAD_RIGHT: return 124;
            case KeyEvent.KEYCODE_DPAD_DOWN: return 125;
            case KeyEvent.KEYCODE_DPAD_UP: return 126;
            default: return -1;
        }
    }

    private static int modifiers(int state) {
        int meta = KeyEvent.normalizeMetaState(state);
        int flags = 0;
        if ((meta & (KeyEvent.META_CTRL_ON | KeyEvent.META_META_ON)) != 0) flags |= 1;
        if ((meta & KeyEvent.META_ALT_ON) != 0) flags |= 2;
        if ((meta & KeyEvent.META_SHIFT_ON) != 0) flags |= 8;
        return flags;
    }

    private void sendKey(int code, int modifiers) {
        sender.send('k', new byte[]{(byte) code, (byte) modifiers});
        callbacks.typed();
    }

    private void sendText(String text, int modifiers) {
        int offset = 0;
        while (offset < text.length()) {
            int end = Math.min(text.length(), offset + 320);
            if (end < text.length() && Character.isHighSurrogate(text.charAt(end - 1))) end--;
            byte[] unicode = text.substring(offset, end).getBytes(StandardCharsets.UTF_8);
            ByteBuffer data = ByteBuffer.allocate(unicode.length + 1);
            data.put((byte) modifiers).put(unicode);
            sender.send('t', data.array());
            offset = end;
        }
        if (!text.isEmpty()) callbacks.typed();
    }
}
