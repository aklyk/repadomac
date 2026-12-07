package com.aklyk.repadomac.android;

import android.content.Context;
import android.text.InputType;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.SurfaceView;
import android.view.ViewConfiguration;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;

final class RemoteInputView extends SurfaceView {
    interface Sender {
        void send(int kind, byte[] payload);
    }

    private enum Touch { IDLE, TAP, DRAG, TWO_FINGERS, SCROLL, IGNORE }

    private final Sender sender;
    private final int slop;
    private final float scrollScale;
    private Touch touch = Touch.IDLE;
    private boolean ready;
    private long inputGeneration;
    private long twoFingersSince;
    private float startX, startY, lastX, lastY, scrollX, scrollY;

    RemoteInputView(Context context, Sender sender) {
        super(context);
        this.sender = sender;
        slop = ViewConfiguration.get(context).getScaledTouchSlop();
        scrollScale = 1 / getResources().getDisplayMetrics().density;
        setFocusable(true);
        setFocusableInTouchMode(true);
    }

    void setInputReady(boolean ready) {
        if (this.ready == ready) return;
        this.ready = ready;
        if (!ready) {
            inputGeneration++;
            touch = Touch.IDLE;
            hideKeyboard();
        }
    }

    void showKeyboard() {
        if (ready && requestFocus()) {
            getContext().getSystemService(InputMethodManager.class).showSoftInput(this, InputMethodManager.SHOW_IMPLICIT);
        }
    }

    private void hideKeyboard() {
        getContext().getSystemService(InputMethodManager.class).hideSoftInputFromWindow(getWindowToken(), 0);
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
                touch = Touch.TAP;
                if ((event.getButtonState() & MotionEvent.BUTTON_SECONDARY) != 0) {
                    rightClick(x, y);
                    touch = Touch.IGNORE;
                }
                break;
            case MotionEvent.ACTION_POINTER_DOWN:
                finishGesture(true);
                if (event.getPointerCount() != 2) {
                    touch = Touch.IGNORE;
                    break;
                }
                startX = lastX = (x + event.getX(1)) * 0.5f;
                startY = lastY = (y + event.getY(1)) * 0.5f;
                twoFingersSince = event.getEventTime();
                scrollX = scrollY = 0;
                touch = Touch.TWO_FINGERS;
                break;
            case MotionEvent.ACTION_MOVE:
                if (touch == Touch.TWO_FINGERS || touch == Touch.SCROLL) {
                    moveTwoFingers((x + event.getX(1)) * 0.5f, (y + event.getY(1)) * 0.5f);
                } else {
                    if (touch == Touch.TAP && pastSlop(x, y)) {
                        pointer(0, startX, startY, modifiers(event.getMetaState()));
                        touch = Touch.DRAG;
                    }
                    if (touch == Touch.DRAG) pointer(1, x, y, 0);
                    lastX = x;
                    lastY = y;
                }
                break;
            case MotionEvent.ACTION_POINTER_UP:
                if (touch == Touch.TWO_FINGERS && event.getEventTime() - twoFingersSince < 350) {
                    rightClick(startX, startY);
                }
                finishGesture(false);
                touch = Touch.IGNORE;
                break;
            case MotionEvent.ACTION_UP:
                if (touch == Touch.TAP) {
                    pointer(0, x, y, modifiers(event.getMetaState()));
                    pointer(2, x, y, 0);
                    performClick();
                }
                lastX = x;
                lastY = y;
                finishGesture(false);
                break;
            case MotionEvent.ACTION_CANCEL:
                finishGesture(true);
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
        if (!ready || event.getActionMasked() != MotionEvent.ACTION_SCROLL) return super.onGenericMotionEvent(event);
        scroll(Math.round(event.getAxisValue(MotionEvent.AXIS_HSCROLL) * 24),
               Math.round(event.getAxisValue(MotionEvent.AXIS_VSCROLL) * 24), event.getX(), event.getY(), 0);
        return true;
    }

    private boolean pastSlop(float x, float y) {
        return Math.hypot(x - startX, y - startY) >= slop;
    }

    private void moveTwoFingers(float x, float y) {
        if (touch == Touch.TWO_FINGERS) {
            if (!pastSlop(x, y)) return;
            touch = Touch.SCROLL;
            scroll(0, 0, x, y, 1);
        } else {
            scrollX += (x - lastX) * scrollScale;
            scrollY += (y - lastY) * scrollScale;
            int horizontal = (int) scrollX;
            int vertical = (int) scrollY;
            scrollX -= horizontal;
            scrollY -= vertical;
            if (horizontal != 0 || vertical != 0) scroll(horizontal, vertical, x, y, 2);
        }
        lastX = x;
        lastY = y;
    }

    private void finishGesture(boolean cancelled) {
        if (touch == Touch.DRAG) pointer(2, lastX, lastY, 0);
        if (touch == Touch.SCROLL) scroll(0, 0, lastX, lastY, cancelled ? 8 : 4);
        touch = Touch.IDLE;
    }

    private void pointer(int phase, float x, float y, int modifiers) {
        ByteBuffer data = ByteBuffer.allocate(phase == 0 && modifiers != 0 ? 6 : 5);
        data.put((byte) phase);
        point(data, x, y);
        if (data.hasRemaining()) data.put((byte) modifiers);
        sender.send('T', data.array());
    }

    private void rightClick(float x, float y) {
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
        return data.putShort(normalize(x, getWidth())).putShort(normalize(y, getHeight()));
    }

    private static short normalize(float value, int size) {
        return (short) Math.round(65535 * Math.max(0, Math.min(1, value / Math.max(1, size - 1))));
    }

    @Override public boolean onCheckIsTextEditor() { return ready; }

    @Override public InputConnection onCreateInputConnection(EditorInfo settings) {
        if (!ready) return null;
        settings.inputType = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            | InputType.TYPE_TEXT_FLAG_MULTI_LINE;
        settings.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_FLAG_NO_FULLSCREEN;
        long generation = inputGeneration;
        return new BaseInputConnection(this, false) {
            private String composing = "";

            private boolean current() { return ready && generation == inputGeneration; }

            @Override public boolean commitText(CharSequence text, int cursor) {
                if (!current()) return false;
                composing = "";
                sendText(text.toString(), 0);
                return true;
            }

            @Override public boolean setComposingText(CharSequence text, int cursor) {
                if (!current()) return false;
                composing = text.toString();
                return true;
            }

            @Override public boolean finishComposingText() {
                if (current() && !composing.isEmpty()) sendText(composing, 0);
                composing = "";
                return true;
            }

            @Override public boolean deleteSurroundingText(int before, int after) {
                if (!current()) return false;
                if (!composing.isEmpty() && before > 0) {
                    int count = Math.min(before, composing.codePointCount(0, composing.length()));
                    composing = composing.substring(0, composing.offsetByCodePoints(composing.length(), -count));
                    before -= count;
                }
                for (int i = 0; i < Math.min(before, 64); i++) sendKey(51, 0);
                return true;
            }

            @Override public boolean sendKeyEvent(KeyEvent event) {
                if (!current()) return false;
                if (event.getAction() == KeyEvent.ACTION_DOWN) return forwardKey(event);
                return true;
            }
        };
    }

    @Override public boolean onKeyDown(int code, KeyEvent event) {
        return (ready && forwardKey(event)) || super.onKeyDown(code, event);
    }

    private boolean forwardKey(KeyEvent event) {
        int mods = modifiers(event.getMetaState());
        int key = macKey(event.getKeyCode());
        if (key >= 0) {
            sendKey(key, mods);
            return true;
        }
        int unicode = event.getUnicodeChar(event.getMetaState() & (KeyEvent.META_SHIFT_ON | KeyEvent.META_CAPS_LOCK_ON));
        if (unicode <= 0 || !Character.isValidCodePoint(unicode)) return false;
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
    }
}
