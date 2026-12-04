package com.aklyk.repadomac.android;

import android.app.Activity;
import android.graphics.Color;
import android.os.Bundle;
import android.view.Gravity;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.TextView;
import java.util.Locale;
import java.util.UUID;

public final class ViewerActivity extends Activity implements SurfaceHolder.Callback {
    private FrameLayout content;
    private SurfaceView video;
    private TextView status;
    private UsbViewer viewer;
    private String deviceId;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        getWindow().getDecorView().setSystemUiVisibility(
            View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_FULLSCREEN
                | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);

        deviceId = getPreferences(MODE_PRIVATE).getString("deviceId", null);
        if (deviceId == null) {
            deviceId = UUID.randomUUID().toString().replace("-", "");
            getPreferences(MODE_PRIVATE).edit().putString("deviceId", deviceId).apply();
        }

        content = new FrameLayout(this);
        content.setBackgroundColor(Color.BLACK);
        video = new SurfaceView(this);
        video.getHolder().addCallback(this);
        content.addView(video, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));
        status = new TextView(this);
        status.setTextColor(Color.WHITE);
        status.setBackgroundColor(0xB0222222);
        status.setPadding(16, 8, 16, 8);
        status.setText("Waiting for RePadoMac over USB");
        content.addView(status, new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.START));
        setContentView(content);
    }

    @Override public void surfaceCreated(SurfaceHolder holder) {
        viewer = new UsbViewer(holder.getSurface(), deviceId, new UsbViewer.Listener() {
            @Override public void format(int width, int height) {
                runOnUiThread(() -> {
                    if (content.getWidth() > 0 && content.getHeight() > 0) {
                        double scale = Math.min(content.getWidth() / (double) width,
                                                content.getHeight() / (double) height);
                        video.setLayoutParams(new FrameLayout.LayoutParams(
                            (int) Math.round(width * scale), (int) Math.round(height * scale), Gravity.CENTER));
                    }
                    status.setText(width + "×" + height + " · USB");
                });
            }

            @Override public void stats(int width, int height, double fps) {
                showStatus(String.format(Locale.US, "%d×%d · %.1f FPS to surface · USB", width, height, fps));
            }

            @Override public void status(String message) { showStatus(message); }
        });
        viewer.start();
    }

    private void showStatus(String message) { runOnUiThread(() -> status.setText(message)); }

    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {}

    @Override public void surfaceDestroyed(SurfaceHolder holder) {
        if (viewer != null) {
            viewer.close();
            viewer = null;
        }
    }
}
