package com.droidbox.home;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.media.AudioManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.os.StatFs;
import android.provider.Settings;
import android.telephony.TelephonyManager;
import android.util.DisplayMetrics;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.view.WindowManager;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.SeekBar;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * 1:1 复刻苹果 iOS 26 风格「设置」App（圆角卡片分组 + 顶部大标题 + 苹果彩色小图标行 + 真实硬件控制）
 * - 左上角与底部悬浮条均可一键返回桌面，鼠标操作无比顺手
 * - 支持真实调节亮度、音量、深色外观、应用列表管理、存储空间统计、关于本机，并保留进入底层系统详细设置入口
 */
public class IosSettingsActivity extends Activity {

    private boolean isDarkTheme = true;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        int uiMode = getResources().getConfiguration().uiMode & android.content.res.Configuration.UI_MODE_NIGHT_MASK;
        isDarkTheme = (uiMode == android.content.res.Configuration.UI_MODE_NIGHT_YES);

        Window w = getWindow();
        w.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
        int bgColor = isDarkTheme ? Color.parseColor("#000000") : Color.parseColor("#F2F2F7");
        w.setStatusBarColor(bgColor);
        w.setNavigationBarColor(bgColor);

        setContentView(buildContent());
    }

    private View buildContent() {
        int pageBg = isDarkTheme ? Color.parseColor("#000000") : Color.parseColor("#F2F2F7");
        int cardBg = isDarkTheme ? Color.parseColor("#1C1C1E") : Color.parseColor("#FFFFFF");
        int textPrimary = isDarkTheme ? Color.WHITE : Color.parseColor("#000000");
        int textSecondary = isDarkTheme ? Color.parseColor("#8E8E93") : Color.parseColor("#6E6E73");
        int dividerCol = isDarkTheme ? Color.parseColor("#2C2C2E") : Color.parseColor("#E5E5EA");

        LinearLayout outer = new LinearLayout(this);
        outer.setOrientation(LinearLayout.VERTICAL);
        outer.setBackgroundColor(pageBg);

        // 顶部 iOS 导航条（左上角「‹ 主屏幕」随时一键回去！）
        LinearLayout navTop = new LinearLayout(this);
        navTop.setOrientation(LinearLayout.HORIZONTAL);
        navTop.setGravity(Gravity.CENTER_VERTICAL);
        navTop.setPadding(dp(14), dp(40), dp(14), dp(6));

        TextView backHome = new TextView(this);
        backHome.setText("‹ 主屏幕");
        backHome.setTextColor(Color.parseColor("#0A84FF"));
        backHome.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        backHome.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        backHome.setPadding(dp(4), dp(6), dp(12), dp(6));
        backHome.setOnClickListener(v -> finish());
        navTop.addView(backHome);

        outer.addView(navTop);

        ScrollView scroll = new ScrollView(this);
        scroll.setVerticalScrollBarEnabled(false);

        LinearLayout container = new LinearLayout(this);
        container.setOrientation(LinearLayout.VERTICAL);
        container.setPadding(dp(16), dp(2), dp(16), dp(80));

        // 苹果标志性超大加粗标题「设置」
        TextView bigTitle = new TextView(this);
        bigTitle.setText("设置");
        bigTitle.setTextColor(textPrimary);
        bigTitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 34);
        bigTitle.setTypeface(Typeface.create("sans-serif", Typeface.BOLD));
        bigTitle.setPadding(dp(4), 0, 0, dp(14));
        container.addView(bigTitle);

        // 顶部 Apple ID 风格个人设备名片卡
        container.addView(buildProfileCard(cardBg, textPrimary, textSecondary));
        addSectionGap(container, 18);

        // 分组 1：无线与网络
        LinearLayout netGroup = makeCardGroup(cardBg);
        addChevronRow(netGroup, "无线局域网", "已连接", "#0A84FF", "W", textPrimary, textSecondary,
                () -> openSystemAction(Settings.ACTION_WIFI_SETTINGS));
        addRowDivider(netGroup, dividerCol);
        addChevronRow(netGroup, "蜂窝网络", getCarrierLabel(), "#30D158", "5G", textPrimary, textSecondary,
                () -> openSystemAction(Settings.ACTION_DATA_ROAMING_SETTINGS));
        addRowDivider(netGroup, dividerCol);
        addChevronRow(netGroup, "蓝牙", "关闭", "#0A84FF", "B", textPrimary, textSecondary,
                () -> openSystemAction(Settings.ACTION_BLUETOOTH_SETTINGS));
        container.addView(netGroup);
        addSectionGap(container, 18);

        // 分组 2：显示、声音与实时滑块（纯 iOS 风格直接拖动生效！）
        LinearLayout mediaGroup = makeCardGroup(cardBg);
        addBrightnessSliderRow(mediaGroup, textPrimary, textSecondary);
        addRowDivider(mediaGroup, dividerCol);
        addVolumeSliderRow(mediaGroup, textPrimary, textSecondary);
        addRowDivider(mediaGroup, dividerCol);
        addChevronRow(mediaGroup, "显示与外观", isDarkTheme ? "深色" : "浅色", "#0A84FF", "Aa", textPrimary, textSecondary,
                () -> openSystemAction(Settings.ACTION_DISPLAY_SETTINGS));
        addRowDivider(mediaGroup, dividerCol);
        addChevronRow(mediaGroup, "声音与触感", "", "#FF375F", "♪", textPrimary, textSecondary,
                () -> openSystemAction(Settings.ACTION_SOUND_SETTINGS));
        container.addView(mediaGroup);
        addSectionGap(container, 18);

        // 分组 3：通用、存储、应用与隐私
        LinearLayout genGroup = makeCardGroup(cardBg);
        addChevronRow(genGroup, "关于本机", "Android " + Build.VERSION.RELEASE, "#8E8E93", "i", textPrimary, textSecondary,
                this::showAboutDialog);
        addRowDivider(genGroup, dividerCol);
        addChevronRow(genGroup, "存储空间", getStorageSummary(), "#8E8E93", "▤", textPrimary, textSecondary,
                () -> openSystemAction(Settings.ACTION_INTERNAL_STORAGE_SETTINGS));
        addRowDivider(genGroup, dividerCol);
        addChevronRow(genGroup, "已安装的应用", countUserApps() + " 个应用", "#5E5CE6", "⊞", textPrimary, textSecondary,
                this::showUserAppsManagerDialog);
        addRowDivider(genGroup, dividerCol);
        addChevronRow(genGroup, "语言与日期", "简体中文 · 上海", "#30D158", "中", textPrimary, textSecondary,
                () -> openSystemAction(Settings.ACTION_LOCALE_SETTINGS));
        addRowDivider(genGroup, dividerCol);
        addChevronRow(genGroup, "隐私与安全性", "", "#0A84FF", "🛡", textPrimary, textSecondary,
                () -> openSystemAction(Settings.ACTION_PRIVACY_SETTINGS));
        container.addView(genGroup);
        addSectionGap(container, 18);

        // 分组 4：底层 Android 高级系统设置直达（兜底需要全部底层开关时）
        LinearLayout advGroup = makeCardGroup(cardBg);
        addChevronRow(advGroup, "系统原生完整设置", "高级选项", "#FF9F0A", "⚙", textPrimary, textSecondary,
                () -> openSystemAction(Settings.ACTION_SETTINGS));
        container.addView(advGroup);

        scroll.addView(container);
        outer.addView(scroll, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, 0, 1.0f));
        return outer;
    }

    private View buildProfileCard(int cardBg, int textPrimary, int textSecondary) {
        LinearLayout card = makeCardGroup(cardBg);
        card.setOrientation(LinearLayout.HORIZONTAL);
        card.setGravity(Gravity.CENTER_VERTICAL);
        card.setPadding(dp(16), dp(14), dp(16), dp(14));

        // 苹果风格渐变圆形头像
        TextView avatar = new TextView(this);
        avatar.setText("DB");
        avatar.setTextColor(Color.WHITE);
        avatar.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
        avatar.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
        avatar.setGravity(Gravity.CENTER);
        GradientDrawable avBg = new GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                new int[]{Color.parseColor("#38BDF8"), Color.parseColor("#10B981")}
        );
        avBg.setShape(GradientDrawable.OVAL);
        avatar.setBackground(avBg);
        card.addView(avatar, new LinearLayout.LayoutParams(dp(54), dp(54)));

        LinearLayout info = new LinearLayout(this);
        info.setOrientation(LinearLayout.VERTICAL);
        info.setPadding(dp(14), 0, 0, 0);

        TextView name = new TextView(this);
        name.setText(Build.MANUFACTURER + " " + Build.MODEL);
        name.setTextColor(textPrimary);
        name.setTextSize(TypedValue.COMPLEX_UNIT_SP, 19);
        name.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        info.addView(name);

        DisplayMetrics dm = getResources().getDisplayMetrics();
        int swDp = Math.round(Math.min(dm.widthPixels, dm.heightPixels) / dm.density);
        TextView sub = new TextView(this);
        sub.setText(String.format(Locale.CHINA, "ARM64 原生引擎 · Android %s · sw%ddp 手机形态", Build.VERSION.RELEASE, swDp));
        sub.setTextColor(textSecondary);
        sub.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        sub.setPadding(0, dp(2), 0, 0);
        info.addView(sub);

        card.addView(info, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f));

        TextView chevron = new TextView(this);
        chevron.setText("›");
        chevron.setTextColor(textSecondary);
        chevron.setTextSize(TypedValue.COMPLEX_UNIT_SP, 22);
        card.addView(chevron);

        card.setOnClickListener(v -> showAboutDialog());
        return card;
    }

    private LinearLayout makeCardGroup(int cardBg) {
        LinearLayout group = new LinearLayout(this);
        group.setOrientation(LinearLayout.VERTICAL);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(cardBg);
        bg.setCornerRadius(dp(14));
        group.setBackground(bg);
        return group;
    }

    private void addChevronRow(LinearLayout parent, String title, String value, String badgeColor,
                               String badgeGlyph, int textPrimary, int textSecondary, Runnable onClick) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(dp(14), dp(12), dp(14), dp(12));

        // 苹果经典 29dp 彩色圆角小图标徽章
        TextView badge = new TextView(this);
        badge.setText(badgeGlyph);
        badge.setTextColor(Color.WHITE);
        badge.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        badge.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
        badge.setGravity(Gravity.CENTER);
        GradientDrawable bBg = new GradientDrawable();
        bBg.setColor(Color.parseColor(badgeColor));
        bBg.setCornerRadius(dp(7));
        badge.setBackground(bBg);
        row.addView(badge, new LinearLayout.LayoutParams(dp(29), dp(29)));

        TextView lbl = new TextView(this);
        lbl.setText(title);
        lbl.setTextColor(textPrimary);
        lbl.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        lbl.setPadding(dp(13), 0, 0, 0);
        row.addView(lbl, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f));

        if (!value.isEmpty()) {
            TextView val = new TextView(this);
            val.setText(value);
            val.setTextColor(textSecondary);
            val.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f);
            val.setPadding(0, 0, dp(8), 0);
            row.addView(val);
        }

        TextView chevron = new TextView(this);
        chevron.setText("›");
        chevron.setTextColor(textSecondary);
        chevron.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
        row.addView(chevron);

        row.setOnClickListener(v -> onClick.run());
        parent.addView(row);
    }

    private void addBrightnessSliderRow(LinearLayout parent, int textPrimary, int textSecondary) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.VERTICAL);
        row.setPadding(dp(14), dp(10), dp(14), dp(10));

        TextView lbl = new TextView(this);
        lbl.setText("屏幕亮度");
        lbl.setTextColor(textSecondary);
        lbl.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        row.addView(lbl);

        SeekBar sb = new SeekBar(this);
        sb.setMax(255);
        int cur = 180;
        try {
            cur = Settings.System.getInt(getContentResolver(), Settings.System.SCREEN_BRIGHTNESS);
        } catch (Exception ignored) {
        }
        sb.setProgress(cur);
        sb.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
                if (!fromUser) return;
                try {
                    if (Settings.System.canWrite(IosSettingsActivity.this)) {
                        Settings.System.putInt(getContentResolver(), Settings.System.SCREEN_BRIGHTNESS, Math.max(20, progress));
                    }
                } catch (Exception ignored) {
                }
            }
            @Override public void onStartTrackingTouch(SeekBar seekBar) {}
            @Override public void onStopTrackingTouch(SeekBar seekBar) {}
        });
        row.addView(sb);
        parent.addView(row);
    }

    private void addVolumeSliderRow(LinearLayout parent, int textPrimary, int textSecondary) {
        AudioManager am = (AudioManager) getSystemService(Context.AUDIO_SERVICE);
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.VERTICAL);
        row.setPadding(dp(14), dp(10), dp(14), dp(10));

        TextView lbl = new TextView(this);
        lbl.setText("媒体音量");
        lbl.setTextColor(textSecondary);
        lbl.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        row.addView(lbl);

        SeekBar sb = new SeekBar(this);
        int maxVol = am != null ? am.getStreamMaxVolume(AudioManager.STREAM_MUSIC) : 15;
        int curVol = am != null ? am.getStreamVolume(AudioManager.STREAM_MUSIC) : 10;
        sb.setMax(maxVol);
        sb.setProgress(curVol);
        sb.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
                if (fromUser && am != null) {
                    am.setStreamVolume(AudioManager.STREAM_MUSIC, progress, 0);
                }
            }
            @Override public void onStartTrackingTouch(SeekBar seekBar) {}
            @Override public void onStopTrackingTouch(SeekBar seekBar) {}
        });
        row.addView(sb);
        parent.addView(row);
    }

    private void addRowDivider(LinearLayout parent, int color) {
        View line = new View(this);
        line.setBackgroundColor(color);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1);
        lp.setMargins(dp(56), 0, 0, 0);
        parent.addView(line, lp);
    }

    private void addSectionGap(LinearLayout parent, int heightDp) {
        parent.addView(new View(this), new LinearLayout.LayoutParams(1, dp(heightDp)));
    }

    private String getStorageSummary() {
        try {
            StatFs sf = new StatFs(Environment.getDataDirectory().getPath());
            double availGB = (double) sf.getAvailableBytes() / (1024 * 1024 * 1024);
            double totalGB = (double) sf.getTotalBytes() / (1024 * 1024 * 1024);
            return String.format(Locale.CHINA, "可用 %.1f GB / %.1f GB", availGB, totalGB);
        } catch (Exception e) {
            return "";
        }
    }

    private int countUserApps() {
        int count = 0;
        PackageManager pm = getPackageManager();
        for (ApplicationInfo info : pm.getInstalledApplications(0)) {
            if ((info.flags & ApplicationInfo.FLAG_SYSTEM) == 0 && !info.packageName.equals(getPackageName())) {
                count++;
            }
        }
        return count;
    }

    private String getCarrierLabel() {
        try {
            TelephonyManager tm = (TelephonyManager) getSystemService(Context.TELEPHONY_SERVICE);
            if (tm != null) {
                String op = tm.getNetworkOperatorName();
                if (op == null || op.trim().isEmpty()) op = tm.getSimOperatorName();
                if (op != null && !op.trim().isEmpty()) return op.trim() + " · LTE";
            }
        } catch (Throwable ignored) {
        }
        return "LTE 在线";
    }

    private void showAboutDialog() {
        DisplayMetrics dm = getResources().getDisplayMetrics();
        int sw = Math.round(Math.min(dm.widthPixels, dm.heightPixels) / dm.density);
        String msg = "机型型号：" + Build.MANUFACTURER + " " + Build.MODEL + "\n"
                + "运营商：" + getCarrierLabel() + "\n"
                + "设备形态：真机手机（sw" + sw + "dp < 600dp 防平板）\n"
                + "分辨率：" + dm.widthPixels + " × " + dm.heightPixels + " (" + dm.densityDpi + " DPI)\n"
                + "系统版本：Android " + Build.VERSION.RELEASE + " (API " + Build.VERSION.SDK_INT + ")\n"
                + "指令集架构：" + Build.SUPPORTED_ABIS[0] + "（Apple Silicon 原生零转译）\n"
                + "存储空间：" + getStorageSummary();
        new AlertDialog.Builder(this)
                .setTitle("关于本机")
                .setMessage(msg)
                .setPositiveButton("好", null)
                .show();
    }

    private void showUserAppsManagerDialog() {
        PackageManager pm = getPackageManager();
        final List<ApplicationInfo> userApps = new ArrayList<>();
        final List<String> names = new ArrayList<>();
        for (ApplicationInfo info : pm.getInstalledApplications(0)) {
            if ((info.flags & ApplicationInfo.FLAG_SYSTEM) == 0 && !info.packageName.equals(getPackageName())) {
                userApps.add(info);
                names.add(pm.getApplicationLabel(info) + "  (" + info.packageName + ")");
            }
        }
        if (userApps.isEmpty()) {
            Toast.makeText(this, "暂无第三方应用，可在电脑端 DroidBox「搜索安装 App」一键安装", Toast.LENGTH_SHORT).show();
            return;
        }
        new AlertDialog.Builder(this)
                .setTitle("已安装的第三方应用（点击卸载/管理）")
                .setItems(names.toArray(new String[0]), (d, which) -> {
                    String pkg = userApps.get(which).packageName;
                    Intent i = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS);
                    i.setData(Uri.parse("package:" + pkg));
                    startActivity(i);
                })
                .setNegativeButton("关闭", null)
                .show();
    }

    private void openSystemAction(String action) {
        try {
            startActivity(new Intent(action));
        } catch (Exception e) {
            try {
                startActivity(new Intent(Settings.ACTION_SETTINGS));
            } catch (Exception ignored) {
            }
        }
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }
}
