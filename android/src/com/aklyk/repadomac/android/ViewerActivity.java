package com.aklyk.repadomac.android;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.graphics.Point;
import android.graphics.PointF;
import android.graphics.RectF;
import android.os.Bundle;
import android.text.InputType;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.SurfaceHolder;
import android.view.View;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.SeekBar;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;
import java.util.Locale;
import java.util.List;
import java.util.UUID;

public final class ViewerActivity extends Activity implements SurfaceHolder.Callback {
    private static final String MANUAL_MAC_ADDRESS = "manualMacAddress";
    private static final String SCROLL_SENSITIVITY = "scrollSensitivity";
    private static final String SCROLL_ACCELERATION = "scrollAcceleration";
    private static final String USED_RADIAL_MENU = "usedRadialMenu";
    private FrameLayout content;
    private RemoteInputView video;
    private VideoViewport viewport;
    private RegionSelector selector;
    private RemoteKeyboardOverlay keyboard;
    private RadialMenu radial;
    private TextView status;
    private TextView menuHint;
    private LinearLayout waitingActions;
    private StreamViewer viewer;
    private MacDiscovery discovery;
    private TabletFeatures features;
    private SharedPreferences preferences;
    private String deviceId;
    private MacEndpoint manualMacAddress;
    private int surfaceGeneration;
    private boolean foreground;
    private boolean videoReady;
    private boolean receivedVideo;
    private boolean disconnectedByUser;
    private Switch settingsAudio;
    private TextView settingsStats;
    private String metrics = "";
    private boolean updatingAudio;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        getWindow().getDecorView().setSystemUiVisibility(
            View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_FULLSCREEN
                | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);

        preferences = getPreferences(MODE_PRIVATE);
        deviceId = preferences.getString("deviceId", null);
        if (deviceId == null) {
            deviceId = UUID.randomUUID().toString().replace("-", "");
            preferences.edit().putString("deviceId", deviceId).apply();
        }
        manualMacAddress = MacEndpoint.parse(preferences.getString(MANUAL_MAC_ADDRESS, null));
        features = new TabletFeatures(this, preferences, this::sendControl);

        FrameLayout window = new FrameLayout(this);
        Point screen = new Point();
        getWindowManager().getDefaultDisplay().getRealSize(screen);
        // The window observes IME resize. The stream and its input surface
        // keep the display's height, so the IME can only translate the picture.
        content = new FrameLayout(this);
        window.addView(content, new FrameLayout.LayoutParams(-1, screen.y, Gravity.TOP));
        content.setBackgroundColor(Color.BLACK);
        viewport = new VideoViewport(this);
        viewport.holder().addCallback(this);
        content.addView(viewport, new FrameLayout.LayoutParams(-1, -1));
        video = new RemoteInputView(this, viewport, this::sendControl, new RemoteInputView.Callbacks() {
            @Override public void tapped(PointF source) { keyboard.tapped(source); }
            @Override public void typed() { keyboard.typed(); }
            @Override public void systemGesture() { resetZoom(true); }
        });
        content.addView(video, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
        keyboard = new RemoteKeyboardOverlay(this, content, viewport, video, preferences, this::sendControl);
        video.setScrollOptions(preferences.getInt(SCROLL_SENSITIVITY, 40), preferences.getBoolean(SCROLL_ACCELERATION, false));
        status = new TextView(this);
        status.setTextColor(Color.WHITE);
        status.setBackgroundColor(0xB0222222);
        status.setPadding(16, 8, 16, 8);
        status.setText("Waiting for RePadoMac");
        content.addView(status, new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.START));
        waitingActions = new LinearLayout(this);
        waitingActions.addView(action("Settings", v -> showSettings()));
        waitingActions.addView(action("Connection", v -> showConnection()));
        content.addView(waitingActions, new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.END));
        menuHint = action("Swipe inward from either edge for controls", v -> dismissMenuHint());
        FrameLayout.LayoutParams hintPosition = new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        hintPosition.topMargin = (int) (18 * getResources().getDisplayMetrics().density);
        content.addView(menuHint, hintPosition);
        menuHint.setVisibility(View.GONE);
        radial = new RadialMenu(this, new RadialMenu.Delegate() {
            @Override public boolean ready() { return videoReady && !features.waitingForDisplay(); }
            @Override public boolean zoomed() { return viewport.isZoomed(); }
            @Override public boolean disconnected() { return disconnectedByUser; }
            @Override public List<TabletFeatures.Display> displays() { return features.displays(); }
            @Override public int selectedDisplay() { return features.selectedDisplay(); }
            @Override public void opened() { dismissMenuHint(); }
            @Override public void choose(RadialMenu.Action action, int displayId) { menuAction(action, displayId); }
        });
        content.addView(radial, new FrameLayout.LayoutParams(-1, -1));
        setContentView(window);
    }

    private void dismissMenuHint() {
        preferences.edit().putBoolean(USED_RADIAL_MENU, true).apply();
        menuHint.setVisibility(View.GONE);
    }

    @Override public boolean dispatchTouchEvent(MotionEvent event) {
        if (radial == null || selector != null) return super.dispatchTouchEvent(event);
        return radial.handle(event, super::dispatchTouchEvent, keyboard.visibleBottom());
    }

    private void menuAction(RadialMenu.Action action, int displayId) {
        switch (action) {
            case KEYBOARD: keyboard.toggle(); break;
            case EXTRA_KEYS: keyboard.toggleExtraKeys(); break;
            case ZOOM: toggleZoom(); break;
            case SETTINGS: showSettings(); break;
            case CONNECTION: toggleConnection(); break;
            case DISPLAYS:
                List<TabletFeatures.Display> displays = features.displays();
                if (displayId == 0) {
                    if (displays.size() > 2 || displays.size() == 2 && !displays.get(0).extended && !displays.get(1).extended) {
                        displayId = features.lastPhysicalDisplay();
                    } else {
                        for (TabletFeatures.Display display : displays) {
                            if (display.id != features.selectedDisplay()) { displayId = display.id; break; }
                        }
                    }
                }
                selectDisplay(displayId);
                break;
            default: break;
        }
    }

    private void toggleConnection() {
        if (disconnectedByUser) {
            disconnectedByUser = false;
            startViewer(viewport.holder());
        } else {
            disconnectedByUser = true;
            stopViewer();
            status.setText("Disconnected");
        }
    }

    private void sendControl(int kind, byte[] payload) {
        StreamViewer active = viewer;
        if (active != null) active.sendControl(kind, payload);
    }

    private void toggleZoom() {
        if (!videoReady || features.waitingForDisplay()) return;
        if (viewport.isZoomed()) {
            resetZoom(true);
            return;
        }
        keyboard.dismiss();
        viewport.moveUp(0, false);
        RectF picture = viewport.visiblePicture();
        if (picture.isEmpty() || selector != null) return;
        selector = new RegionSelector(this, picture, (source, selection) -> {
            if (source != selector) return;
            removeSelector();
            if (selection == null) return;
            PointF begin = viewport.sourcePoint(selection.left, selection.top);
            PointF end = viewport.sourcePoint(selection.right, selection.bottom);
            RectF region = new RectF(begin.x, begin.y, end.x, end.y);
            if (region.isEmpty()) return;
            viewport.setZoom(region);
            if (features.supports(TabletFeatures.SHARP_ZOOM)) {
                viewport.rememberFullPicture(() -> sendControl('z', VideoViewport.encode(region)));
            }
        });
        content.addView(selector, new FrameLayout.LayoutParams(-1, -1));
    }

    private void resetZoom(boolean tellMac) {
        removeSelector();
        if (tellMac && viewport.isZoomed() && features.supports(TabletFeatures.SHARP_ZOOM)) {
            sendControl('z', VideoLink.EMPTY);
        }
        viewport.setZoom(null);
    }

    private void removeSelector() {
        RegionSelector previous = selector;
        selector = null;
        if (previous != null) content.removeView(previous);
    }

    private void showSettings() {
        keyboard.reset();
        LinearLayout items = new LinearLayout(this);
        items.setOrientation(LinearLayout.VERTICAL);
        int spacing = (int) (18 * getResources().getDisplayMetrics().density);
        items.setPadding(spacing, 0, spacing, spacing / 2);
        AlertDialog dialog = new AlertDialog.Builder(this).setTitle("Settings").setView(items)
            .setPositiveButton("Done", null).create();
        TextView displays = action("Display source", v -> {
            dialog.dismiss();
            showDisplays();
        });
        displays.setEnabled(!features.displays().isEmpty() && !features.waitingForDisplay());
        items.addView(displays);
        items.addView(action("Connection", v -> {
            dialog.dismiss();
            showConnection();
        }));
        Switch audio = new Switch(this);
        audio.setText("Stream system audio");
        settingsAudio = audio;
        updateAudioSetting();
        audio.setOnCheckedChangeListener((control, enabled) -> {
            if (!updatingAudio) features.setAudioEnabled(enabled);
        });
        items.addView(audio);
        Switch extra = new Switch(this);
        extra.setText("Show extra keys with keyboard");
        extra.setChecked(keyboard.linked());
        extra.setOnCheckedChangeListener((control, enabled) -> keyboard.setLinked(enabled));
        items.addView(extra);
        items.addView(action("Brightness", v -> {
            dialog.dismiss();
            showBrightness();
        }));
        items.addView(action("Scrolling", v -> {
            dialog.dismiss();
            showScrolling();
        }));
        TextView stats = new TextView(this);
        stats.setText(metrics);
        settingsStats = stats;
        items.addView(stats);
        dialog.setOnDismissListener(ignored -> {
            settingsAudio = null;
            settingsStats = null;
        });
        dialog.show();
    }

    private void updateAudioSetting() {
        if (settingsAudio == null) return;
        updatingAudio = true;
        settingsAudio.setChecked(features.audioEnabled());
        settingsAudio.setEnabled(features.audioAvailable());
        updatingAudio = false;
    }

    private void showScrolling() {
        LinearLayout items = new LinearLayout(this);
        items.setOrientation(LinearLayout.VERTICAL);
        int spacing = (int) (18 * getResources().getDisplayMetrics().density);
        items.setPadding(spacing, 0, spacing, spacing / 2);
        TextView percent = new TextView(this);
        SeekBar scale = new SeekBar(this);
        scale.setMax(95);
        scale.setProgress(preferences.getInt(SCROLL_SENSITIVITY, 40) - 5);
        scale.setContentDescription("Scroll sensitivity");
        Switch acceleration = new Switch(this);
        acceleration.setText("Scroll acceleration");
        acceleration.setChecked(preferences.getBoolean(SCROLL_ACCELERATION, false));
        Runnable apply = () -> {
            int current = scale.getProgress() + 5;
            boolean accelerated = acceleration.isChecked();
            percent.setText(current + "%");
            preferences.edit().putInt(SCROLL_SENSITIVITY, current).putBoolean(SCROLL_ACCELERATION, accelerated).apply();
            video.setScrollOptions(current, accelerated);
        };
        percent.setText((scale.getProgress() + 5) + "%");
        scale.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override public void onProgressChanged(SeekBar bar, int progress, boolean fromUser) {
                if (fromUser) apply.run();
            }
            @Override public void onStartTrackingTouch(SeekBar bar) {}
            @Override public void onStopTrackingTouch(SeekBar bar) {}
        });
        acceleration.setOnCheckedChangeListener((control, enabled) -> apply.run());
        items.addView(percent);
        items.addView(scale);
        items.addView(acceleration);
        new AlertDialog.Builder(this).setTitle("Scrolling").setView(items).setPositiveButton("Done", null).show();
    }

    private void showDisplays() {
        List<TabletFeatures.Display> displays = features.displays();
        if (displays.isEmpty()) return;
        String[] names = new String[displays.size()];
        int selected = -1;
        for (int i = 0; i < displays.size(); i++) {
            TabletFeatures.Display display = displays.get(i);
            names[i] = display.name + (display.extended ? " · Extended" : "");
            if (display.id == features.selectedDisplay()) selected = i;
        }
        new AlertDialog.Builder(this).setTitle("Display source").setSingleChoiceItems(names, selected, (dialog, index) -> {
            selectDisplay(displays.get(index).id);
            dialog.dismiss();
        }).setNegativeButton(android.R.string.cancel, null).show();
    }

    private void selectDisplay(int id) {
        if (id == 0 || id == features.selectedDisplay() || features.waitingForDisplay()) return;
        resetZoom(true);
        keyboard.reset();
        features.selectDisplay(id);
        updateInputReady();
    }

    private void showBrightness() {
        String[] modes = {"Off", "Extended display", "Mirror", "Both modes"};
        AlertDialog.Builder dialog = new AlertDialog.Builder(this).setTitle("Sync brightness")
            .setSingleChoiceItems(modes, features.brightnessModes(), (view, mode) -> features.setBrightnessModes(mode))
            .setPositiveButton("Done", null);
        if (features.negotiated()) dialog.setNeutralButton("Match current levels", (view, key) -> features.matchBrightness());
        if (features.brightnessMatched()) dialog.setNegativeButton("Reset match", (view, key) -> features.resetBrightnessMatch());
        dialog.show();
    }

    private TextView action(String label, View.OnClickListener onClick) {
        TextView action = new TextView(this);
        action.setText(label);
        action.setTextColor(Color.WHITE);
        action.setBackgroundColor(0xB0222222);
        action.setGravity(Gravity.CENTER);
        action.setMinHeight((int) (48 * getResources().getDisplayMetrics().density));
        action.setPadding(24, 0, 24, 0);
        action.setOnClickListener(onClick);
        return action;
    }

    private void showConnection() {
        if (disconnectedByUser) {
            toggleConnection();
            return;
        }
        String[] modes = {"USB first", "Wi-Fi only"};
        int selected = preferences.getBoolean(StreamViewer.USB_PREFERRED, true) ? 0 : 1;
        new AlertDialog.Builder(this).setTitle("Connection")
            .setSingleChoiceItems(modes, selected, (dialog, choice) -> {
                if (choice == 1 && !preferences.contains(StreamViewer.PAIRING_KEY)) {
                    Toast.makeText(this, "Connect over USB once to pair", Toast.LENGTH_LONG).show();
                    return;
                }
                if (viewer != null) viewer.selectMode(choice == 0);
                dialog.dismiss();
            })
            .setNeutralButton("Mac address…", (dialog, button) -> chooseMacAddress())
            .setPositiveButton("Done", null).show();
    }

    private void chooseMacAddress() {
        EditText address = new EditText(this);
        address.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        address.setSingleLine(true);
        address.setHint("IP address or hostname");
        address.setText(manualMacAddress == null ? "" : manualMacAddress.toString());
        AlertDialog dialog = new AlertDialog.Builder(this)
            .setTitle("Mac address")
            .setView(address)
            .setNegativeButton(android.R.string.cancel, null)
            .setNeutralButton("Find automatically", (view, button) -> setMacAddress(null))
            .setPositiveButton("Save", null)
            .create();
        dialog.setOnShowListener(ignored -> dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            MacEndpoint endpoint = MacEndpoint.parse(address.getText().toString());
            if (endpoint == null) {
                address.setError("Enter an IPv4 address or hostname, with optional port");
                return;
            }
            setMacAddress(endpoint);
            dialog.dismiss();
        }));
        dialog.show();
    }

    private void setMacAddress(MacEndpoint endpoint) {
        manualMacAddress = endpoint;
        SharedPreferences.Editor editor = preferences.edit();
        if (endpoint == null) editor.remove(MANUAL_MAC_ADDRESS);
        else editor.putString(MANUAL_MAC_ADDRESS, endpoint.toString());
        editor.apply();
        if (viewer != null) viewer.setManualAddress(endpoint);
    }

    @Override public void surfaceCreated(SurfaceHolder holder) {
        startViewer(holder);
    }

    @Override protected void onResume() {
        super.onResume();
        foreground = true;
        features.foreground(true);
        startViewer(viewport.holder());
    }

    @Override protected void onPause() {
        foreground = false;
        radial.cancel();
        features.foreground(false);
        stopViewer();
        super.onPause();
    }

    private void startViewer(SurfaceHolder holder) {
        if (!foreground || disconnectedByUser || viewer != null || !holder.getSurface().isValid()) return;
        int generation = ++surfaceGeneration;
        viewer = new StreamViewer(holder.getSurface(), deviceId, preferences, manualMacAddress, new StreamViewer.Listener() {
            @Override public void format(int width, int height, boolean wifi) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation) return;
                    viewport.setFormat(width, height);
                    receivedVideo = true;
                    videoReady = true;
                    updateInputReady();
                    keyboard.layout();
                });
            }

            @Override public void stats(int width, int height, double fps, boolean wifi) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation || features.waitingForDisplay() || !videoReady) return;
                    metrics = String.format(Locale.US, "%d×%d · %.1f FPS · %s", width, height, fps, wifi ? "Wi-Fi" : "USB");
                    if (settingsStats != null) settingsStats.setText(metrics);
                });
            }

            @Override public void status(String message) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation) return;
                    waitingForVideo();
                    status.setText(receivedVideo ? "Waiting for the stream to recover…" : message);
                });
            }

            @Override public void record(int type, byte[] payload) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation) return;
                    features.record(type, payload);
                    if (type == 'c') {
                        video.setCapabilities(features.supports(TabletFeatures.PHASED_SCROLL),
                                              features.supports(TabletFeatures.POINTER_MODIFIERS));
                        updateInputReady();
                    }
                    if (type == 'a') {
                        updateAudioSetting();
                        updateInputReady();
                    }
                    if (type == 'f') keyboard.receiveFocus(payload);
                    if (type == 'd') {
                        if (features.waitingForDisplay()) {
                            resetZoom(false);
                            keyboard.reset();
                        }
                        updateInputReady();
                        if (payload.length == 5 && (payload[0] & 8) != 0) {
                            Toast.makeText(ViewerActivity.this, "The Mac could not capture that display", Toast.LENGTH_SHORT).show();
                        }
                    }
                    if (type == 'l' && payload.length == 3 && (payload[0] & 128) != 0) {
                        Toast.makeText(ViewerActivity.this, features.brightnessStatus(), Toast.LENGTH_SHORT).show();
                    }
                });
            }

            @Override public void displayPresented(int revision) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation) return;
                    features.displayPresented(revision);
                    updateInputReady();
                });
            }

            @Override public void encodedRegion(long region) {
                runOnUiThread(() -> {
                    if (surfaceGeneration == generation) viewport.setEncodedRegion(region);
                });
            }
        });
        discovery = new MacDiscovery(this, viewer::setDiscovered);
        discovery.start();
        viewer.start();
    }

    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {}

    @Override public void surfaceDestroyed(SurfaceHolder holder) {
        stopViewer();
    }

    private void stopViewer() {
        surfaceGeneration++;
        waitingForVideo();
        if (discovery != null) {
            discovery.stop();
            discovery = null;
        }
        if (viewer != null) {
            viewer.close();
            viewer = null;
        }
    }

    private void waitingForVideo() {
        videoReady = false;
        metrics = "";
        if (settingsStats != null) settingsStats.setText(metrics);
        resetZoom(false);
        viewport.setEncodedRegion(0);
        viewport.clearSnapshot();
        features.disconnected();
        updateAudioSetting();
        updateInputReady();
    }

    private void updateInputReady() {
        boolean ready = videoReady && !features.waitingForDisplay();
        viewport.setStreamVisible(videoReady);
        video.setInputReady(ready);
        keyboard.capabilities(ready && features.negotiated(), features.audioAvailable());
        status.setVisibility(ready ? View.GONE : View.VISIBLE);
        waitingActions.setVisibility(ready ? View.GONE : View.VISIBLE);
        menuHint.setVisibility(ready && !preferences.getBoolean(USED_RADIAL_MENU, false) ? View.VISIBLE : View.GONE);
        if (features.waitingForDisplay()) status.setText("Switching display…");
    }

    @Override public void onBackPressed() {
        if (selector != null) resetZoom(false);
        else if (radial.visible()) radial.cancel();
        else super.onBackPressed();
    }
}
