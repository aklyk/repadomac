package com.aklyk.repadomac.android;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.os.Bundle;
import android.text.InputType;
import android.view.Gravity;
import android.view.SurfaceHolder;
import android.view.View;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;
import java.util.Locale;
import java.util.UUID;

public final class ViewerActivity extends Activity implements SurfaceHolder.Callback {
    private static final String WIFI_HOST = "wifiHost";
    private static final String USE_WIFI = "useWifi";
    private FrameLayout content;
    private RemoteInputView video;
    private TextView status;
    private TextView switchLink;
    private StreamViewer viewer;
    private SharedPreferences preferences;
    private String deviceId;
    private String wifiHost;
    private int surfaceGeneration;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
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
        wifiHost = preferences.getBoolean(USE_WIFI, false) ? preferences.getString(WIFI_HOST, null) : null;

        content = new FrameLayout(this);
        content.setBackgroundColor(Color.BLACK);
        video = new RemoteInputView(this, (kind, payload) -> {
            StreamViewer active = viewer;
            if (active != null) active.sendControl(kind, payload);
        });
        video.getHolder().addCallback(this);
        content.addView(video, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
        status = new TextView(this);
        status.setTextColor(Color.WHITE);
        status.setBackgroundColor(0xB0222222);
        status.setPadding(16, 8, 16, 8);
        status.setText("Waiting for RePadoMac over " + (wifiHost == null ? "USB" : "Wi-Fi"));
        content.addView(status, new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.START));
        LinearLayout actions = new LinearLayout(this);
        actions.addView(action("Keyboard", v -> video.showKeyboard()));
        switchLink = action(wifiHost == null ? "Wi-Fi" : "USB", v -> {
            if (wifiHost == null) chooseMac();
            else selectHost(null);
        });
        actions.addView(switchLink);
        content.addView(actions, new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.END));
        setContentView(content);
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

    private void chooseMac() {
        if (!preferences.contains(StreamViewer.PAIRING_KEY)) {
            Toast.makeText(this, "Connect to RePadoMac over USB first", Toast.LENGTH_LONG).show();
            return;
        }
        EditText address = new EditText(this);
        address.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        address.setSingleLine(true);
        address.setHint("Mac IP address or hostname");
        address.setText(preferences.getString(WIFI_HOST, preferences.getString(StreamViewer.PAIRED_HOST, "")));
        AlertDialog dialog = new AlertDialog.Builder(this)
            .setTitle("Connect over Wi-Fi")
            .setView(address)
            .setNegativeButton(android.R.string.cancel, null)
            .setPositiveButton("Connect", null)
            .create();
        dialog.setOnShowListener(ignored -> dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            String host = address.getText().toString().trim();
            if (!host.matches("[A-Za-z0-9][A-Za-z0-9.-]{0,252}")) {
                address.setError("Enter an IPv4 address or hostname");
                return;
            }
            selectHost(host);
            dialog.dismiss();
        }));
        dialog.show();
    }

    private void selectHost(String host) {
        wifiHost = host;
        video.setInputReady(false);
        SharedPreferences.Editor editor = preferences.edit().putBoolean(USE_WIFI, host != null);
        if (host != null) editor.putString(WIFI_HOST, host);
        editor.apply();
        switchLink.setText(host == null ? "Wi-Fi" : "USB");
        if (viewer != null) viewer.selectHost(host);
    }

    @Override public void surfaceCreated(SurfaceHolder holder) {
        int generation = ++surfaceGeneration;
        viewer = new StreamViewer(holder.getSurface(), deviceId, preferences, wifiHost, new StreamViewer.Listener() {
            @Override public void format(int width, int height, boolean wifi) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation || wifi != (wifiHost != null)) return;
                    if (content.getWidth() > 0 && content.getHeight() > 0) {
                        double scale = Math.min(content.getWidth() / (double) width,
                                                content.getHeight() / (double) height);
                        video.setLayoutParams(new FrameLayout.LayoutParams(
                            (int) Math.round(width * scale), (int) Math.round(height * scale), Gravity.CENTER));
                    }
                    video.setInputReady(true);
                    status.setText(width + "×" + height + " · " + (wifi ? "Wi-Fi" : "USB"));
                });
            }

            @Override public void stats(int width, int height, double fps, boolean wifi) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation || wifi != (wifiHost != null)) return;
                    status.setText(String.format(Locale.US, "%d×%d · %.1f FPS to surface · %s",
                                                 width, height, fps, wifi ? "Wi-Fi" : "USB"));
                });
            }

            @Override public void status(String message) {
                runOnUiThread(() -> {
                    if (surfaceGeneration != generation) return;
                    video.setInputReady(false);
                    status.setText(message);
                });
            }
        });
        viewer.start();
    }

    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {}

    @Override public void surfaceDestroyed(SurfaceHolder holder) {
        surfaceGeneration++;
        video.setInputReady(false);
        if (viewer != null) {
            viewer.close();
            viewer = null;
        }
    }
}
