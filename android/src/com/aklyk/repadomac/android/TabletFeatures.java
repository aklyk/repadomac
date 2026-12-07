package com.aklyk.repadomac.android;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.os.BatteryManager;
import android.provider.Settings;
import android.view.WindowManager;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Features in the common Mac/tablet control protocol. All methods run on the UI thread. */
final class TabletFeatures {
    static final int PHASED_SCROLL = 1 << 1;
    static final int SHARP_ZOOM = 1 << 2;
    static final int POINTER_MODIFIERS = 1 << 6;
    private static final int CLIPBOARD = 1;
    private static final int BATTERY = 1 << 3;
    private static final int BATTERY_POWER = 1 << 4;
    private static final int DISPLAY_LIST = 1 << 5;
    private static final int MAX_CLIPBOARD = 128 * 1024;
    private static final String BRIGHTNESS_MODES = "brightnessModes";
    private static final String MAC_MATCH = "brightnessMacMatch";
    private static final String TABLET_MATCH = "brightnessTabletMatch";

    static final class Display {
        final int id;
        final String name;
        final boolean extended;

        Display(int id, String name, boolean extended) {
            this.id = id;
            this.name = name;
            this.extended = extended;
        }
    }

    static final class Bitrate {
        final byte link;
        final int current;
        final List<Integer> presets;

        Bitrate(byte link, int current, List<Integer> presets) {
            this.link = link;
            this.current = current;
            this.presets = presets;
        }

        String title() { return link == 0 ? "USB bitrate" : "Wi-Fi bitrate"; }
    }

    private final Activity activity;
    private final SharedPreferences preferences;
    private final RemoteInputView.Sender sender;
    private final ClipboardManager clipboard;
    private final ClipboardManager.OnPrimaryClipChangedListener clipboardListener = this::clipboardChanged;
    private final BroadcastReceiver battery = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent state) { reportBattery(state); }
    };
    private boolean foreground;
    private boolean batteryRegistered;
    private boolean clipboardRegistered;
    private boolean negotiated;
    private boolean audioAvailable;
    private boolean audioEnabled;
    private boolean waitingForDisplay, waitingForSavedDisplay;
    private Bitrate bitrate;
    private int capabilities;
    private int revision;
    private int presentedRevision;
    private int lastBattery = -1;
    private String lastClipboard;
    private List<Display> displays = Collections.emptyList();
    private int selectedDisplay, lastPhysicalDisplay;
    private Float brightnessBeforeSync;
    private float macLevel = -1;
    private int brightnessMode;
    private Float pendingCalibration;
    private String brightnessStatus = "";

    TabletFeatures(Activity activity, SharedPreferences preferences, RemoteInputView.Sender sender) {
        this.activity = activity;
        this.preferences = preferences;
        this.sender = sender;
        clipboard = activity.getSystemService(ClipboardManager.class);
    }

    void foreground(boolean active) {
        if (foreground == active) return;
        foreground = active;
        updateServices();
        if (negotiated) sendBrightnessSubscription();
        if (!active) {
            pendingCalibration = null;
            macLevel = -1;
        }
        applyBrightness();
    }

    void disconnected() {
        negotiated = false;
        capabilities = 0;
        audioAvailable = audioEnabled = false;
        revision = presentedRevision = 0;
        waitingForDisplay = waitingForSavedDisplay = false;
        bitrate = null;
        displays = Collections.emptyList();
        selectedDisplay = lastPhysicalDisplay = 0;
        macLevel = -1;
        brightnessMode = 0;
        pendingCalibration = null;
        brightnessStatus = "";
        updateServices();
        applyBrightness();
    }

    void record(int type, byte[] payload) {
        switch (type) {
            case 'c':
                if (payload.length != 2 || payload[0] != 1) return;
                int previous = capabilities;
                capabilities = payload[1] & 255;
                if (!negotiated) {
                    negotiated = true;
                    sendBrightnessSubscription();
                }
                if ((previous & DISPLAY_LIST) == 0 && supports(DISPLAY_LIST)) sender.send('D', VideoLink.EMPTY);
                updateServices();
                break;
            case 'a':
                if (payload.length == 1) {
                    audioAvailable = true;
                    audioEnabled = payload[0] == 1;
                }
                break;
            case 'D':
                receiveDisplays(payload);
                break;
            case 'b':
                if (payload.length < 3 || payload.length > 19 || (payload.length & 1) == 0) return;
                ByteBuffer rates = ByteBuffer.wrap(payload);
                byte link = rates.get();
                if (link != 0 && link != 1) return;
                int current = rates.getShort() & 65535;
                List<Integer> presets = new ArrayList<>();
                while (rates.hasRemaining()) presets.add(rates.getShort() & 65535);
                bitrate = new Bitrate(link, current, presets);
                break;
            case 'd':
                if (payload.length != 5) return;
                revision = ByteBuffer.wrap(payload, 1, 4).getInt();
                waitingForSavedDisplay = (payload[0] & 16) != 0;
                waitingForDisplay = waitingForSavedDisplay ||
                    ((payload[0] & 8) == 0 && revision != 0 && revision != presentedRevision);
                applyBrightness();
                break;
            case 'l':
                receiveBrightness(payload);
                break;
            case 'p':
                receiveClipboard(payload);
                break;
            default:
                break;
        }
    }

    boolean supports(int capability) { return (capabilities & capability) != 0; }
    boolean negotiated() { return negotiated; }
    boolean audioAvailable() { return audioAvailable; }
    boolean audioEnabled() { return audioEnabled; }
    boolean waitingForDisplay() { return waitingForDisplay; }
    boolean waitingForSavedDisplay() { return waitingForSavedDisplay; }
    Bitrate bitrate() { return bitrate; }
    List<Display> displays() { return displays; }
    int selectedDisplay() { return selectedDisplay; }
    int lastPhysicalDisplay() { return lastPhysicalDisplay; }

    void setAudioEnabled(boolean enabled) {
        if (audioAvailable) sender.send('a', new byte[]{(byte) (enabled ? 1 : 0)});
    }

    void setBitrate(byte link, int kbps) {
        if (bitrate == null || bitrate.link != link || !bitrate.presets.contains(kbps)) return;
        sender.send('b', ByteBuffer.allocate(3).put(link).putShort((short) kbps).array());
    }

    void openMacScreen() {
        if (waitingForSavedDisplay) sender.send('d', new byte[]{2});
    }

    void selectDisplay(int id) {
        if (id == 0 || (!waitingForSavedDisplay && (waitingForDisplay || id == selectedDisplay))) return;
        for (Display display : displays) {
            if (display.id == id) {
                waitingForDisplay = true;
                sender.send('D', ByteBuffer.allocate(4).putInt(id).array());
                return;
            }
        }
    }

    void displayPresented(int marker) {
        presentedRevision = marker;
        if (marker == revision && !waitingForSavedDisplay) {
            waitingForDisplay = false;
            applyBrightness();
        }
    }

    private void receiveDisplays(byte[] payload) {
        if (payload.length == 0 || payload.length > 16 * 1024) return;
        try {
            JSONObject message = new JSONObject(new String(payload, StandardCharsets.UTF_8));
            JSONArray entries = message.getJSONArray("displays");
            List<Display> found = new ArrayList<>();
            for (int i = 0; i < entries.length(); i++) {
                JSONObject entry = entries.getJSONObject(i);
                int id = (int) entry.getLong("id");
                if (id != 0) found.add(new Display(id, entry.getString("name"), entry.getBoolean("isVirtual")));
            }
            displays = Collections.unmodifiableList(found);
            selectedDisplay = (int) message.getLong("selected");
            lastPhysicalDisplay = (int) message.getLong("lastPhysical");
        } catch (JSONException ignored) {
            // Retain the previous list when an incomplete update arrives.
        }
    }

    private void updateServices() {
        boolean useClipboard = foreground && supports(CLIPBOARD);
        if (useClipboard != clipboardRegistered) {
            clipboardRegistered = useClipboard;
            lastClipboard = null;
            if (useClipboard) clipboard.addPrimaryClipChangedListener(clipboardListener);
            else clipboard.removePrimaryClipChangedListener(clipboardListener);
        }
        boolean useBattery = foreground && supports(BATTERY);
        if (useBattery != batteryRegistered) {
            batteryRegistered = useBattery;
            lastBattery = -1;
            if (useBattery) {
                Intent state = activity.registerReceiver(battery, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
                if (state != null) reportBattery(state);
            } else {
                activity.unregisterReceiver(battery);
            }
        }
    }

    private void reportBattery(Intent state) {
        if (!batteryRegistered) return;
        int level = state.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
        int scale = state.getIntExtra(BatteryManager.EXTRA_SCALE, 0);
        int value = level < 0 || scale <= 0 ? 255 : Math.min(100, Math.round(100f * level / scale));
        if (value != 255 && supports(BATTERY_POWER) && state.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0) value |= 128;
        if (lastBattery != value) {
            lastBattery = value;
            sender.send('j', new byte[]{(byte) value});
        }
    }

    private void clipboardChanged() {
        if (!clipboardRegistered) return;
        ClipData data = clipboard.getPrimaryClip();
        if (data == null || data.getItemCount() != 1 || !data.getDescription().hasMimeType(ClipDescription.MIMETYPE_TEXT_PLAIN)) return;
        CharSequence value = data.getItemAt(0).getText();
        if (value == null) return;
        String text = value.toString();
        if (text.equals(lastClipboard)) return;
        byte[] bytes = text.getBytes(StandardCharsets.UTF_8);
        if (bytes.length > MAX_CLIPBOARD) return;
        lastClipboard = text;
        sender.send('p', bytes);
    }

    private void receiveClipboard(byte[] bytes) {
        if (!clipboardRegistered || bytes.length > MAX_CLIPBOARD) return;
        String text = new String(bytes, StandardCharsets.UTF_8);
        if (text.equals(lastClipboard)) return;
        lastClipboard = text;
        clipboard.setPrimaryClip(ClipData.newPlainText("RePadoMac", text));
    }

    int brightnessModes() { return preferences.getInt(BRIGHTNESS_MODES, 0) & 3; }
    String brightnessStatus() { return brightnessStatus; }
    boolean brightnessMatched() { return preferences.contains(MAC_MATCH) && preferences.contains(TABLET_MATCH); }

    void setBrightnessModes(int modes) {
        preferences.edit().putInt(BRIGHTNESS_MODES, modes & 3).apply();
        sendBrightnessSubscription();
        applyBrightness();
    }

    void matchBrightness() {
        if (!foreground || !negotiated || pendingCalibration != null) return;
        float current = activity.getWindow().getAttributes().screenBrightness;
        if (current < 0) {
            int system = Settings.System.getInt(activity.getContentResolver(), Settings.System.SCREEN_BRIGHTNESS, 128);
            current = system / 255f;
        }
        pendingCalibration = clamp(current);
        brightnessStatus = "Reading MacBook brightness…";
        sender.send('l', VideoLink.EMPTY);
    }

    void resetBrightnessMatch() {
        pendingCalibration = null;
        preferences.edit().remove(MAC_MATCH).remove(TABLET_MATCH).apply();
        brightnessStatus = "";
        applyBrightness();
    }

    private void sendBrightnessSubscription() {
        if (negotiated) sender.send('l', new byte[]{(byte) (foreground ? brightnessModes() : 0)});
    }

    private void receiveBrightness(byte[] data) {
        if (data.length != 3 || (data[0] & 127) > 2) return;
        int level = ByteBuffer.wrap(data, 1, 2).getShort() & 65535;
        if ((data[0] & 128) != 0) {
            if (pendingCalibration == null) return;
            if (level <= 10_000) {
                preferences.edit().putFloat(MAC_MATCH, level / 10_000f).putFloat(TABLET_MATCH, pendingCalibration).apply();
                brightnessStatus = "Current brightness levels matched.";
            } else brightnessStatus = "MacBook brightness is unavailable.";
            pendingCalibration = null;
        } else {
            brightnessMode = data[0] & 127;
            macLevel = level <= 10_000 ? level / 10_000f : -1;
        }
        applyBrightness();
    }

    private void applyBrightness() {
        WindowManager.LayoutParams window = activity.getWindow().getAttributes();
        if (!foreground || macLevel < 0 || (brightnessModes() & brightnessMode) == 0) {
            if (brightnessBeforeSync == null) return;
            window.screenBrightness = brightnessBeforeSync;
            brightnessBeforeSync = null;
        } else {
            if (waitingForDisplay) return;
            if (brightnessBeforeSync == null) brightnessBeforeSync = window.screenBrightness;
            window.screenBrightness = matchedBrightness(macLevel);
        }
        activity.getWindow().setAttributes(window);
    }

    private float matchedBrightness(float level) {
        if (!brightnessMatched()) return level;
        float mac = preferences.getFloat(MAC_MATCH, 0);
        float tablet = preferences.getFloat(TABLET_MATCH, 0);
        if (mac <= 0 || mac >= 1) return clamp(level + tablet - mac);
        if (level < mac) return tablet * level / mac;
        return tablet + (1f - tablet) * (level - mac) / (1f - mac);
    }

    private static float clamp(float value) { return Math.max(0, Math.min(1, value)); }
}
