package com.aklyk.repadomac.android;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.accessibility.AccessibilityEvent;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;

final class SettingsSheet extends FrameLayout {
    private static final int PANEL = 0xff1d1f24;
    private static final int ROW = 0xff282b32;
    private static final int SECONDARY = 0xffb7bec8;
    private static final int ACCENT = 0xff78b3ff;
    private static final int SELECTED = 0xff234575;
    private final LinearLayout panel;
    private final ScrollView scroll;
    private final LinearLayout body;
    private final TextView title;
    private final TextView back;

    SettingsSheet(Context context, Runnable close, Runnable goBack) {
        super(context);
        View dimmer = new View(context);
        dimmer.setBackgroundColor(0x72000000);
        dimmer.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        dimmer.setOnClickListener(v -> close.run());
        addView(dimmer, new LayoutParams(-1, -1));

        panel = new LinearLayout(context);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setBackgroundColor(PANEL);
        panel.setClickable(true);
        panel.setFocusableInTouchMode(true);
        panel.setElevation(dp(8));
        addView(panel, new LayoutParams(dp(346), -1, Gravity.END));

        LinearLayout header = new LinearLayout(context);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setPadding(dp(14), dp(12), dp(14), dp(5));
        back = button("‹", goBack);
        back.setTextSize(26);
        back.setContentDescription("Back");
        header.addView(back, new LinearLayout.LayoutParams(dp(44), dp(48)));
        title = text("", 22, Color.WHITE);
        title.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        title.setPadding(dp(8), 0, 0, 0);
        header.addView(title, new LinearLayout.LayoutParams(0, -2, 1));
        TextView done = button("Done", close);
        header.addView(done, new LinearLayout.LayoutParams(dp(64), dp(48)));
        panel.addView(header, new LinearLayout.LayoutParams(-1, -2));

        scroll = new ScrollView(context);
        scroll.setClipToPadding(false);
        scroll.setPadding(dp(20), 0, dp(20), dp(20));
        body = new LinearLayout(context);
        body.setOrientation(LinearLayout.VERTICAL);
        scroll.addView(body, new ScrollView.LayoutParams(-1, -2));
        panel.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        setVisibility(GONE);
    }

    void show(String name, boolean nested) {
        title.setText(name);
        back.setVisibility(nested ? VISIBLE : GONE);
        body.removeAllViews();
        scroll.scrollTo(0, 0);
        if (getVisibility() == VISIBLE) {
            panel.requestFocus();
            return;
        }
        setVisibility(VISIBLE);
        panel.requestFocus();
        panel.setTranslationX(dp(346));
        panel.animate().translationX(0).setDuration(150).start();
        sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED);
    }

    void hide() {
        panel.animate().cancel();
        setVisibility(GONE);
    }

    TextView detail(String value) {
        TextView view = text(value, 13, SECONDARY);
        view.setPadding(dp(12), dp(8), dp(12), dp(10));
        add(view);
        return view;
    }

    TextView row(String name, String value, Runnable action) {
        LinearLayout row = new LinearLayout(getContext());
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setMinimumHeight(dp(48));
        row.setPadding(dp(12), dp(4), dp(12), dp(4));
        row.setBackground(ripple(ROW));
        if (action != null) row.setOnClickListener(v -> action.run());
        TextView label = text(name, 15, Color.WHITE);
        row.addView(label, new LinearLayout.LayoutParams(0, -2, 1));
        TextView trailing = text(value, 13, SECONDARY);
        trailing.setGravity(Gravity.END);
        trailing.setMaxWidth(dp(160));
        trailing.setEllipsize(TextUtils.TruncateAt.END);
        trailing.setSingleLine(true);
        row.addView(trailing);
        addRow(row);
        return trailing;
    }

    Switch switchRow(String name, boolean checked) {
        Switch control = new Switch(getContext());
        control.setText(name);
        control.setTextColor(Color.WHITE);
        control.setTextSize(15);
        control.setShowText(false);
        control.setBackground(ripple(ROW));
        control.setPadding(dp(12), dp(8), dp(12), dp(8));
        control.setMinimumHeight(dp(48));
        control.setThumbTintList(new ColorStateList(
            new int[][]{{android.R.attr.state_checked}, {}}, new int[]{ACCENT, 0xffd0d5df}));
        control.setTrackTintList(new ColorStateList(
            new int[][]{{android.R.attr.state_checked}, {}}, new int[]{0xff456da5, 0xff9399a4}));
        control.setChecked(checked);
        addRow(control);
        return control;
    }

    TextView button(String name, Runnable action) {
        TextView view = text(name, 14, ACCENT);
        view.setGravity(Gravity.CENTER);
        view.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        view.setMinHeight(dp(48));
        view.setPadding(dp(10), 0, dp(10), 0);
        view.setBackground(ripple(Color.TRANSPARENT));
        view.setOnClickListener(v -> action.run());
        return view;
    }

    void setModeSelected(TextView button, boolean selected) {
        if (Boolean.valueOf(selected).equals(button.getTag())) return;
        button.setTag(selected);
        button.setSelected(selected);
        button.setTextColor(selected ? Color.WHITE : SECONDARY);
        button.setBackground(ripple(selected ? SELECTED : ROW));
    }

    void add(View view) {
        body.addView(view, new LinearLayout.LayoutParams(-1, -2));
    }

    void gap(int size) {
        body.addView(new View(getContext()), new LinearLayout.LayoutParams(-1, dp(size)));
    }

    int dp(float value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private void addRow(View view) {
        LinearLayout.LayoutParams placement = new LinearLayout.LayoutParams(-1, -2);
        placement.bottomMargin = dp(4);
        body.addView(view, placement);
    }

    private TextView text(String value, int size, int color) {
        TextView view = new TextView(getContext());
        view.setText(value);
        view.setTextSize(size);
        view.setTextColor(color);
        return view;
    }

    private RippleDrawable ripple(int color) {
        GradientDrawable fill = new GradientDrawable();
        fill.setCornerRadius(dp(8));
        fill.setColor(color);
        return new RippleDrawable(ColorStateList.valueOf(0x26ffffff), fill, null);
    }
}
