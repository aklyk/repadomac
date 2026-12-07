package com.aklyk.repadomac.android;

import android.app.Activity;
import android.content.SharedPreferences;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Point;
import android.graphics.PointF;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.text.InputType;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.SurfaceHolder;
import android.view.View;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.SeekBar;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;
import java.util.Locale;
import java.util.List;
import java.util.UUID;

public final class ViewerActivity extends Activity implements SurfaceHolder.Callback {
    private enum Page { CLOSED, SETTINGS, DISPLAYS, MAC_ADDRESS, BRIGHTNESS, SCROLLING, BITRATE }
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
    private SettingsSheet sheet;
    private Page page = Page.CLOSED;
    private TextView status;
    private TextView waitingDetail;
    private TextView reconnect;
    private TextView openMacScreen;
    private TextView switchingDisplay;
    private TextView menuHint;
    private LinearLayout waiting;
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
    private String connectionStatus = "Waiting for RePadoMac";
    private Switch settingsAudio;
    private TextView settingsStats;
    private TextView settingsDisplay;
    private TextView settingsUSB;
    private TextView settingsWiFi;
    private String metrics = "";
    private boolean updatingAudio;
    private final Runnable hideHint = this::dismissMenuHint;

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
        sheet = new SettingsSheet(this, this::closeSettings, this::showSettings);
        waiting = new LinearLayout(this);
        waiting.setOrientation(LinearLayout.VERTICAL);
        waiting.setGravity(Gravity.CENTER_HORIZONTAL);
        waiting.setPadding(sheet.dp(24), 0, sheet.dp(24), 0);
        ImageView icon = new ImageView(this);
        icon.setImageResource(R.drawable.repadomac);
        icon.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        waiting.addView(icon, new LinearLayout.LayoutParams(sheet.dp(64), sheet.dp(64)));
        status = new TextView(this);
        status.setTextColor(Color.WHITE);
        status.setTextSize(21);
        status.setGravity(Gravity.CENTER);
        status.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        status.setPadding(0, sheet.dp(16), 0, 0);
        status.setText(connectionStatus);
        waiting.addView(status, new LinearLayout.LayoutParams(-2, -2));
        waitingDetail = new TextView(this);
        waitingDetail.setTextColor(0xffb7bec8);
        waitingDetail.setTextSize(14);
        waitingDetail.setGravity(Gravity.CENTER);
        waitingDetail.setMaxWidth(sheet.dp(350));
        waitingDetail.setPadding(0, sheet.dp(8), 0, sheet.dp(10));
        waiting.addView(waitingDetail, new LinearLayout.LayoutParams(-1, -2));
        LinearLayout actions = new LinearLayout(this);
        reconnect = sheet.button("Reconnect", this::restartConnection);
        actions.addView(reconnect, new LinearLayout.LayoutParams(-2, -2));
        openMacScreen = sheet.button("Open Mac Screen", features::openMacScreen);
        actions.addView(openMacScreen, new LinearLayout.LayoutParams(-2, -2));
        actions.addView(sheet.button("Settings", this::showSettings), new LinearLayout.LayoutParams(-2, -2));
        waiting.addView(actions, new LinearLayout.LayoutParams(-2, -2));
        content.addView(waiting, new FrameLayout.LayoutParams(-2, -2, Gravity.CENTER));

        switchingDisplay = overlayLabel("Switching display…");
        FrameLayout.LayoutParams progressPosition = new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        progressPosition.topMargin = sheet.dp(16);
        content.addView(switchingDisplay, progressPosition);
        switchingDisplay.setVisibility(View.GONE);
        menuHint = overlayLabel("Swipe in from either edge for controls");
        menuHint.setOnClickListener(v -> dismissMenuHint());
        FrameLayout.LayoutParams hintPosition = new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        hintPosition.bottomMargin = sheet.dp(24);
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
        content.addView(sheet, new FrameLayout.LayoutParams(-1, -1));
        setContentView(window);
        updateWaiting();
    }

    private TextView overlayLabel(String text) {
        TextView label = new TextView(this);
        label.setText(text);
        label.setTextSize(13);
        label.setTextColor(Color.WHITE);
        label.setPadding(sheet.dp(14), sheet.dp(8), sheet.dp(14), sheet.dp(8));
        GradientDrawable background = new GradientDrawable();
        background.setColor(0xe31d1f24);
        background.setCornerRadius(sheet.dp(8));
        label.setBackground(background);
        return label;
    }

    private void dismissMenuHint() {
        content.removeCallbacks(hideHint);
        preferences.edit().putBoolean(USED_RADIAL_MENU, true).apply();
        menuHint.setVisibility(View.GONE);
    }

    @Override public boolean dispatchTouchEvent(MotionEvent event) {
        if (radial == null || selector != null || page != Page.CLOSED) return super.dispatchTouchEvent(event);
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
            restartConnection();
        } else {
            disconnectedByUser = true;
            stopViewer();
            connectionStatus = "Disconnected";
            updateWaiting();
        }
    }

    private void restartConnection() {
        disconnectedByUser = false;
        stopViewer();
        connectionStatus = "Connecting…";
        updateWaiting();
        startViewer(viewport.holder());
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

    private void openPage(Page next, String title) {
        keyboard.dismiss();
        settingsAudio = null;
        settingsStats = settingsDisplay = settingsUSB = settingsWiFi = null;
        page = next;
        sheet.show(title, next != Page.SETTINGS);
    }

    private void closeSettings() {
        keyboard.dismiss();
        settingsAudio = null;
        settingsStats = settingsDisplay = settingsUSB = settingsWiFi = null;
        page = Page.CLOSED;
        sheet.hide();
    }

    private void showSettings() {
        keyboard.reset();
        openPage(Page.SETTINGS, "Settings");

        LinearLayout connection = new LinearLayout(this);
        settingsUSB = sheet.button("USB first", () -> selectConnection(true));
        settingsWiFi = sheet.button("Wi-Fi only", () -> selectConnection(false));
        LinearLayout.LayoutParams wifi = new LinearLayout.LayoutParams(0, -2, 1);
        wifi.rightMargin = sheet.dp(5);
        connection.addView(settingsWiFi, wifi);
        connection.addView(settingsUSB, new LinearLayout.LayoutParams(0, -2, 1));
        sheet.add(connection);
        settingsStats = sheet.detail(connectionDetails());
        settingsStats.setSingleLine(true);
        settingsStats.setEllipsize(TextUtils.TruncateAt.END);
        updateConnectionSetting();

        TabletFeatures.Bitrate bitrate = features.bitrate();
        if (bitrate != null) {
            if (bitrate.presets.isEmpty()) sheet.row(bitrate.title(), bitrateText(bitrate.current), null);
            else sheet.row(bitrate.title(), bitrateText(bitrate.current) + " ›", this::showBitrate);
        }

        sheet.row("Mac address", manualMacAddress == null ? "Automatic ›" : manualMacAddress + " ›",
            this::chooseMacAddress);
        sheet.row("Reconnect", "", this::restartConnection);

        sheet.gap(12);
        settingsDisplay = sheet.row("Display source", "", this::showDisplays);
        updateDisplaySetting();
        Switch audio = sheet.switchRow("Stream system audio", features.audioEnabled());
        settingsAudio = audio;
        updateAudioSetting();
        audio.setOnCheckedChangeListener((control, enabled) -> {
            if (!updatingAudio) features.setAudioEnabled(enabled);
        });
        Switch extra = sheet.switchRow("Extra keys with keyboard", keyboard.linked());
        extra.setOnCheckedChangeListener((control, enabled) -> keyboard.setLinked(enabled));
        sheet.row("Brightness", "›", this::showBrightness);
        sheet.row("Scrolling", "›", this::showScrolling);
    }

    private String connectionDetails() {
        if (features.waitingForSavedDisplay()) return "Waiting for display…";
        return videoReady && !metrics.isEmpty() ? metrics : connectionStatus;
    }

    private void updateConnectionSetting() {
        if (settingsUSB == null) return;
        boolean usb = preferences.getBoolean(StreamViewer.USB_PREFERRED, true);
        sheet.setModeSelected(settingsUSB, usb);
        sheet.setModeSelected(settingsWiFi, !usb);
        String details = connectionDetails();
        if (!TextUtils.equals(settingsStats.getText(), details)) settingsStats.setText(details);
    }

    private void selectConnection(boolean usb) {
        if (!usb && !preferences.contains(StreamViewer.PAIRING_KEY)) {
            Toast.makeText(this, "Connect by USB once to pair your Mac", Toast.LENGTH_LONG).show();
            return;
        }
        if (viewer == null) restartConnection();
        if (viewer != null) viewer.selectMode(usb);
        updateConnectionSetting();
    }

    private void updateAudioSetting() {
        if (settingsAudio == null) return;
        updatingAudio = true;
        settingsAudio.setChecked(features.audioEnabled());
        settingsAudio.setEnabled(features.audioAvailable());
        settingsAudio.setAlpha(features.audioAvailable() ? 1f : .45f);
        updatingAudio = false;
    }

    private void updateDisplaySetting() {
        if (settingsDisplay == null) return;
        boolean waiting = features.waitingForSavedDisplay();
        String name = waiting ? "Waiting for display…" : "Waiting";
        for (TabletFeatures.Display display : features.displays()) {
            if (!waiting && display.id == features.selectedDisplay()) name = display.name;
        }
        boolean available = !features.displays().isEmpty() && (!features.waitingForDisplay() || waiting);
        settingsDisplay.setText(available ? name + " ›" : name);
        View row = (View) settingsDisplay.getParent();
        row.setEnabled(available);
        row.setAlpha(available ? 1f : .45f);
    }

    private void showScrolling() {
        openPage(Page.SCROLLING, "Scrolling");
        int sensitivity = preferences.getInt(SCROLL_SENSITIVITY, 40);
        TextView percent = sheet.detail("Sensitivity · " + sensitivity + "%");
        SeekBar scale = new SeekBar(this);
        ColorStateList accent = ColorStateList.valueOf(0xff78b3ff);
        scale.setProgressTintList(accent);
        scale.setThumbTintList(accent);
        scale.setMax(95);
        scale.setProgress(sensitivity - 5);
        scale.setContentDescription("Scroll sensitivity");
        sheet.add(scale);
        sheet.gap(12);
        Switch acceleration = sheet.switchRow("Scroll acceleration", preferences.getBoolean(SCROLL_ACCELERATION, false));
        Runnable apply = () -> {
            int current = scale.getProgress() + 5;
            boolean accelerated = acceleration.isChecked();
            percent.setText("Sensitivity · " + current + "%");
            preferences.edit().putInt(SCROLL_SENSITIVITY, current).putBoolean(SCROLL_ACCELERATION, accelerated).apply();
            video.setScrollOptions(current, accelerated);
        };
        scale.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override public void onProgressChanged(SeekBar bar, int progress, boolean fromUser) {
                if (fromUser) apply.run();
            }
            @Override public void onStartTrackingTouch(SeekBar bar) {}
            @Override public void onStopTrackingTouch(SeekBar bar) {}
        });
        acceleration.setOnCheckedChangeListener((control, enabled) -> apply.run());
    }

    private void showDisplays() {
        openPage(Page.DISPLAYS, "Display source");
        List<TabletFeatures.Display> displays = features.displays();
        if (displays.isEmpty()) sheet.detail("Waiting for the Mac to report its displays.");
        for (TabletFeatures.Display display : displays) {
            String name = display.name + (display.extended ? " · Extended" : "");
            sheet.row(name, !features.waitingForSavedDisplay() && display.id == features.selectedDisplay() ? "✓" : "", () -> {
                selectDisplay(display.id);
                showSettings();
            });
        }
    }

    private void selectDisplay(int id) {
        if (id == 0 || (!features.waitingForSavedDisplay() &&
                (id == features.selectedDisplay() || features.waitingForDisplay()))) return;
        resetZoom(true);
        keyboard.reset();
        features.selectDisplay(id);
        updateInputReady();
    }

    private static String bitrateText(int kbps) {
        return kbps % 1000 == 0 ? (kbps / 1000) + " Mbps" :
            String.format(Locale.US, "%s Mbps", kbps / 1000.0);
    }

    private void showBitrate() {
        TabletFeatures.Bitrate bitrate = features.bitrate();
        if (bitrate == null || bitrate.presets.isEmpty()) {
            showSettings();
            return;
        }
        openPage(Page.BITRATE, bitrate.title());
        for (int preset : bitrate.presets) {
            sheet.row(bitrateText(preset), preset == bitrate.current ? "✓" : "",
                      () -> features.setBitrate(bitrate.link, preset));
        }
    }

    private void showBrightness() {
        openPage(Page.BRIGHTNESS, "Sync brightness");
        String[] modes = {"Off", "Extended display", "Mirror", "Both modes"};
        for (int i = 0; i < modes.length; i++) {
            int mode = i;
            sheet.row(modes[i], i == features.brightnessModes() ? "✓" : "", () -> {
                features.setBrightnessModes(mode);
                showBrightness();
            });
        }
        sheet.gap(12);
        if (features.negotiated()) sheet.row("Match current levels", "", features::matchBrightness);
        if (features.brightnessMatched()) sheet.row("Reset match", "", () -> {
            features.resetBrightnessMatch();
            showBrightness();
        });
    }

    private void chooseMacAddress() {
        openPage(Page.MAC_ADDRESS, "Mac address");
        EditText address = new EditText(this);
        address.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        address.setImeOptions(EditorInfo.IME_ACTION_DONE | EditorInfo.IME_FLAG_NO_EXTRACT_UI);
        address.setSingleLine(true);
        address.setHint("IP address or hostname");
        address.setText(manualMacAddress == null ? "" : manualMacAddress.toString());
        sheet.add(address);
        Runnable save = () -> {
            MacEndpoint endpoint = MacEndpoint.parse(address.getText().toString());
            if (endpoint == null) {
                address.setError("Enter an IPv4 address or hostname, with optional port");
                return;
            }
            setMacAddress(endpoint);
            showSettings();
        };
        address.setOnEditorActionListener((view, action, event) -> {
            if (action != EditorInfo.IME_ACTION_DONE) return false;
            save.run();
            return true;
        });
        sheet.gap(8);
        sheet.row("Save address", "", save);
        sheet.row("Find automatically", manualMacAddress == null ? "✓" : "", () -> {
            setMacAddress(null);
            showSettings();
        });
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
        float refreshRate = getWindowManager().getDefaultDisplay().getRefreshRate();
        viewer = new StreamViewer(holder.getSurface(), deviceId, preferences, manualMacAddress, refreshRate, new StreamViewer.Listener() {
            @Override public void format(int width, int height, boolean wifi) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation) return;
                    viewport.setFormat(width, height);
                    metrics = String.format(Locale.US, "%s · %d×%d", wifi ? "Wi-Fi" : "USB", width, height);
                    receivedVideo = true;
                    videoReady = true;
                    updateInputReady();
                    keyboard.layout();
                });
            }

            @Override public void stats(int width, int height, double fps, boolean wifi) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation || features.waitingForDisplay() || !videoReady) return;
                    String connection = String.format(Locale.US, "%s · %d×%d", wifi ? "Wi-Fi" : "USB", width, height);
                    metrics = fps >= 10 ? connection + " · " + Math.round(fps) + " FPS" : connection;
                    updateConnectionSetting();
                });
            }

            @Override public void status(String message) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation) return;
                    waitingForVideo();
                    connectionStatus = receivedVideo ? "Reconnecting…" : message;
                    updateWaiting();
                    updateConnectionSetting();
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
                    if (type == 'M') updateConnectionSetting();
                    if (type == 'b') {
                        if (page == Page.SETTINGS) showSettings();
                        else if (page == Page.BITRATE) showBitrate();
                    }
                    if (type == 'D') {
                        updateDisplaySetting();
                        if (page == Page.DISPLAYS) showDisplays();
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
        boolean hadBitrate = features.bitrate() != null;
        metrics = "";
        resetZoom(false);
        viewport.setEncodedRegion(0);
        viewport.clearSnapshot();
        features.disconnected();
        if (page == Page.BITRATE || (page == Page.SETTINGS && hadBitrate)) showSettings();
        updateAudioSetting();
        updateInputReady();
    }

    private void updateWaiting() {
        boolean missing = features.waitingForSavedDisplay();
        String title = missing ? "Waiting for display…" : connectionStatus;
        if (!TextUtils.equals(status.getText(), title)) status.setText(title);
        waiting.setVisibility(!videoReady || missing ? View.VISIBLE : View.GONE);
        openMacScreen.setVisibility(missing ? View.VISIBLE : View.GONE);
        reconnect.setVisibility(!missing && disconnectedByUser ? View.VISIBLE : View.GONE);
        boolean needsPairing = !missing && !preferences.contains(StreamViewer.PAIRING_KEY);
        waitingDetail.setVisibility(missing || (!disconnectedByUser && needsPairing) ? View.VISIBLE : View.GONE);
        if (missing) {
            waitingDetail.setText("Your last display is unavailable.");
        } else if (needsPairing) {
            waitingDetail.setText("Open RePadoMac on the Mac, select Android and connect by USB to pair.");
        }
    }

    private void updateInputReady() {
        boolean ready = videoReady && !features.waitingForDisplay();
        viewport.setStreamVisible(videoReady && !features.waitingForSavedDisplay());
        video.setInputReady(ready);
        keyboard.capabilities(ready && features.negotiated(), features.audioAvailable());
        updateWaiting();
        switchingDisplay.setVisibility(videoReady && features.waitingForDisplay() &&
                                       !features.waitingForSavedDisplay() ? View.VISIBLE : View.GONE);
        boolean hint = ready && !preferences.getBoolean(USED_RADIAL_MENU, false);
        if (hint && menuHint.getVisibility() != View.VISIBLE) content.postDelayed(hideHint, 7_000);
        if (!hint) content.removeCallbacks(hideHint);
        menuHint.setVisibility(hint ? View.VISIBLE : View.GONE);
        updateDisplaySetting();
        updateConnectionSetting();
    }

    @Override public void onBackPressed() {
        if (page == Page.SETTINGS) closeSettings();
        else if (page != Page.CLOSED) showSettings();
        else if (selector != null) resetZoom(false);
        else if (radial.visible()) radial.cancel();
        else super.onBackPressed();
    }
}
