package com.droidbox.home;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ColorFilter;
import android.graphics.LinearGradient;
import android.graphics.Outline;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PixelFormat;
import android.graphics.PorterDuff;
import android.graphics.PorterDuffXfermode;
import android.graphics.RadialGradient;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.graphics.drawable.BitmapDrawable;
import android.graphics.drawable.Drawable;
import android.net.Uri;
import android.os.BatteryManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.text.Editable;
import android.text.TextUtils;
import android.text.TextWatcher;
import android.util.DisplayMetrics;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewOutlineProvider;
import android.view.Window;
import android.view.WindowManager;
import android.view.inputmethod.InputMethodManager;
import android.widget.BaseAdapter;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.GridView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Calendar;
import java.util.Collections;
import java.util.Comparator;
import java.util.Date;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/**
 * DroidHome — 1:1 复刻苹果 iOS 26 Liquid Glass 主屏幕
 * - 严格 iOS 主屏构图：顶部并排 2x2 液态毛玻璃组件（日历 + 实时模拟时钟/电量）+ 4 列平铺图标 + Dock 上方迷你「搜索」胶囊 + 悬浮液态玻璃 Dock
 * - 真·光学背景模糊折射（Backdrop Blur Sampling）：每个毛玻璃组件精准折射背后对应屏幕坐标的流体波纹壁纸，叠加 Specular Rim 镜面高光边
 * - 点击迷你「搜索」胶囊弹出全屏毛玻璃 Spotlight 搜索面板，平时主屏极度干净
 * - 1:1 精绘 iPhone 原生系统图标（听筒、现代日历、12 刻度真实表盘时钟、8 瓣彩虹相册、镀膜镜头相机、精密齿轮设置、苹果蓝文件夹）
 */
public class HomeActivity extends Activity {

    private static final Set<String> HIDDEN_PACKAGES = new HashSet<>(Arrays.asList(
            "org.chromium.webview_shell",
            "com.android.quicksearchbox",
            "com.android.stk"
    ));

    private static class AppEntry {
        String label;
        String packageName;
        Drawable icon;
        boolean isUserApp;
    }

    private final List<AppEntry> allApps = new ArrayList<>();
    private final List<AppEntry> homeApps = new ArrayList<>();
    private final List<AppEntry> searchApps = new ArrayList<>();

    private Bitmap sharpWallpaper;
    private Bitmap blurredWallpaper;

    private AppGridAdapter homeAdapter;
    private SearchGridAdapter searchAdapter;
    private LinearLayout dockContainer;
    private FrameLayout spotlightOverlay;
    private EditText spotlightInput;
    private AnalogClockWidgetView clockWidgetView;
    private TextView calWeekdayView;
    private TextView calDayView;
    private TextView calMonthView;

    private final Handler ticker = new Handler(Looper.getMainLooper());
    private final Runnable clockTick = new Runnable() {
        @Override
        public void run() {
            if (clockWidgetView != null) clockWidgetView.invalidate();
            updateCalendarWidget();
            ticker.postDelayed(this, 1000);
        }
    };

    private final BroadcastReceiver packageReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            reloadApps();
        }
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setupEdgeToEdgeWindow();
        generateWallpapers();
        setContentView(buildRootLayout());

        IntentFilter filter = new IntentFilter();
        filter.addAction(Intent.ACTION_PACKAGE_ADDED);
        filter.addAction(Intent.ACTION_PACKAGE_REMOVED);
        filter.addAction(Intent.ACTION_PACKAGE_CHANGED);
        filter.addDataScheme("package");
        registerReceiver(packageReceiver, filter);

        reloadApps();
    }

    @Override
    protected void onResume() {
        super.onResume();
        updateCalendarWidget();
        reloadApps();
        ticker.removeCallbacks(clockTick);
        ticker.post(clockTick);
    }

    @Override
    protected void onPause() {
        super.onPause();
        ticker.removeCallbacks(clockTick);
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        ticker.removeCallbacks(clockTick);
        try {
            unregisterReceiver(packageReceiver);
        } catch (Exception ignored) {
        }
    }

    @Override
    public void onBackPressed() {
        if (spotlightOverlay != null && spotlightOverlay.getVisibility() == View.VISIBLE) {
            closeSpotlight();
        }
    }

    private void setupEdgeToEdgeWindow() {
        Window w = getWindow();
        w.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
        w.setStatusBarColor(Color.TRANSPARENT);
        w.setNavigationBarColor(Color.TRANSPARENT);
        w.getDecorView().setSystemUiVisibility(
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                        | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                        | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
        );
    }

    // MARK: - 1. 苹果 iOS 26 流体波纹壁纸 + 真高斯模糊背景图层生成

    private void generateWallpapers() {
        DisplayMetrics dm = getResources().getDisplayMetrics();
        int w = Math.max(360, dm.widthPixels / 2);
        int h = Math.max(720, dm.heightPixels / 2);

        sharpWallpaper = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(sharpWallpaper);
        Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);

        // 1. iOS 26 深琉璃蓝基底
        p.setShader(new LinearGradient(0, 0, w, h,
                new int[]{
                        Color.parseColor("#041226"),
                        Color.parseColor("#082849"),
                        Color.parseColor("#0A3B5C"),
                        Color.parseColor("#051933")
                },
                new float[]{0f, 0.35f, 0.72f, 1f}, Shader.TileMode.CLAMP));
        c.drawRect(0, 0, w, h, p);

        // 2. 顶部大范围冰川天蓝光斑
        p.setShader(new RadialGradient(w * 0.22f, h * 0.16f, w * 0.95f,
                new int[]{Color.parseColor("#CC38BDF8"), Color.parseColor("#550284C7"), Color.TRANSPARENT},
                new float[]{0f, 0.45f, 1f}, Shader.TileMode.CLAMP));
        c.drawRect(0, 0, w, h, p);

        // 3. 中部斜向流动液态水晶光带（iOS 26 标志性玻璃折射丝带）
        Path ribbon1 = new Path();
        ribbon1.moveTo(-w * 0.2f, h * 0.48f);
        ribbon1.cubicTo(w * 0.25f, h * 0.22f, w * 0.65f, h * 0.62f, w * 1.2f, h * 0.30f);
        ribbon1.lineTo(w * 1.2f, h * 0.56f);
        ribbon1.cubicTo(w * 0.65f, h * 0.80f, w * 0.25f, h * 0.45f, -w * 0.2f, h * 0.72f);
        ribbon1.close();
        p.setShader(new LinearGradient(0, h * 0.25f, w, h * 0.75f,
                new int[]{
                        Color.parseColor("#AA67E8F9"),
                        Color.parseColor("#CC34D399"),
                        Color.parseColor("#BB818CF8"),
                        Color.parseColor("#99EC4899")
                },
                null, Shader.TileMode.CLAMP));
        c.drawPath(ribbon1, p);

        // 4. 第二层柔和青紫光晕丝带（穿过底部 Dock 区域，让液态毛玻璃 Dock 透出绝美色彩折射！）
        Path ribbon2 = new Path();
        ribbon2.moveTo(-w * 0.15f, h * 0.78f);
        ribbon2.cubicTo(w * 0.30f, h * 0.64f, w * 0.70f, h * 0.94f, w * 1.15f, h * 0.72f);
        ribbon2.lineTo(w * 1.15f, h * 1.05f);
        ribbon2.lineTo(-w * 0.15f, h * 1.05f);
        ribbon2.close();
        p.setShader(new LinearGradient(0, h * 0.68f, w, h,
                new int[]{
                        Color.parseColor("#AA6366F1"),
                        Color.parseColor("#CC0EA5E9"),
                        Color.parseColor("#992DD4BF")
                },
                null, Shader.TileMode.CLAMP));
        c.drawPath(ribbon2, p);

        // 5. 高光景深弥散柔光球
        p.setShader(new RadialGradient(w * 0.80f, h * 0.38f, w * 0.60f,
                Color.parseColor("#77E0F2FE"), Color.TRANSPARENT, Shader.TileMode.CLAMP));
        c.drawRect(0, 0, w, h, p);

        // 生成高精度高斯模糊背景图层（供所有 Liquid Glass 组件实时折射采样）
        blurredWallpaper = fastBoxBlur(sharpWallpaper, 18);
    }

    /** 轻量高速多轮模糊算法（零外部依赖，稳定生成丝滑苹果级磨砂 Backdrop） */
    private Bitmap fastBoxBlur(Bitmap src, int radius) {
        int sw = Math.max(120, src.getWidth() / 3);
        int sh = Math.max(240, src.getHeight() / 3);
        Bitmap small = Bitmap.createScaledBitmap(src, sw, sh, true);
        int[] pix = new int[sw * sh];
        int[] tmp = new int[sw * sh];
        small.getPixels(pix, 0, sw, 0, 0, sw, sh);

        int r = Math.max(2, radius / 3);
        for (int pass = 0; pass < 3; pass++) {
            // Horizontal
            for (int y = 0; y < sh; y++) {
                int row = y * sw;
                for (int x = 0; x < sw; x++) {
                    int sr = 0, sg = 0, sb = 0, cnt = 0;
                    int x0 = Math.max(0, x - r);
                    int x1 = Math.min(sw - 1, x + r);
                    for (int k = x0; k <= x1; k++) {
                        int c = pix[row + k];
                        sr += (c >> 16) & 0xFF;
                        sg += (c >> 8) & 0xFF;
                        sb += c & 0xFF;
                        cnt++;
                    }
                    tmp[row + x] = 0xFF000000 | ((sr / cnt) << 16) | ((sg / cnt) << 8) | (sb / cnt);
                }
            }
            // Vertical
            for (int x = 0; x < sw; x++) {
                for (int y = 0; y < sh; y++) {
                    int sr = 0, sg = 0, sb = 0, cnt = 0;
                    int y0 = Math.max(0, y - r);
                    int y1 = Math.min(sh - 1, y + r);
                    for (int k = y0; k <= y1; k++) {
                        int c = tmp[k * sw + x];
                        sr += (c >> 16) & 0xFF;
                        sg += (c >> 8) & 0xFF;
                        sb += c & 0xFF;
                        cnt++;
                    }
                    // 提亮微调模拟苹果 vibrancy 光学增艳毛玻璃
                    int rr = Math.min(255, (sr / cnt) + 18);
                    int gg = Math.min(255, (sg / cnt) + 20);
                    int bb = Math.min(255, (sb / cnt) + 24);
                    pix[y * sw + x] = 0xFF000000 | (rr << 16) | (gg << 8) | bb;
                }
            }
        }
        Bitmap out = Bitmap.createBitmap(sw, sh, Bitmap.Config.ARGB_8888);
        out.setPixels(pix, 0, sw, 0, 0, sw, sh);
        return out;
    }

    // MARK: - 2. 1:1 iOS 26 主屏幕结构搭建

    private View buildRootLayout() {
        FrameLayout rootFrame = new FrameLayout(this);
        rootFrame.setLayoutParams(new ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
        ));

        // 底层高清流体壁纸
        ImageView wallView = new ImageView(this);
        wallView.setScaleType(ImageView.ScaleType.CENTER_CROP);
        wallView.setImageBitmap(sharpWallpaper);
        rootFrame.addView(wallView, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
        ));

        // 主屏幕内容柱（顶部 2x2 双玻璃组件 + 4 列平铺 App + 迷你搜索胶囊 + 悬浮液态玻璃 Dock）
        LinearLayout mainCol = new LinearLayout(this);
        mainCol.setOrientation(LinearLayout.VERTICAL);
        mainCol.setPadding(0, dp(42), 0, dp(60)); // 顶部避让状态栏，底部避让原生防误触三键导航栏
        rootFrame.addView(mainCol, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
        ));

        // A. 顶部 iPhone 标准并排 2×2 Liquid Glass 小组件区
        LinearLayout widgetRow = new LinearLayout(this);
        widgetRow.setOrientation(LinearLayout.HORIZONTAL);
        widgetRow.setPadding(dp(20), dp(4), dp(20), dp(14));

        View calWidget = buildCalendarGlassWidget();
        LinearLayout.LayoutParams wLp1 = new LinearLayout.LayoutParams(0, dp(156), 1.0f);
        wLp1.setMargins(0, 0, dp(8), 0);
        widgetRow.addView(calWidget, wLp1);

        View clockWidget = buildClockBatteryGlassWidget();
        LinearLayout.LayoutParams wLp2 = new LinearLayout.LayoutParams(0, dp(156), 1.0f);
        wLp2.setMargins(dp(8), 0, 0, 0);
        widgetRow.addView(clockWidget, wLp2);

        mainCol.addView(widgetRow);

        // B. 4 列标准 iPhone 图标平铺网格（无抽屉！）
        GridView grid = new GridView(this);
        grid.setNumColumns(4);
        grid.setVerticalSpacing(dp(18));
        grid.setHorizontalSpacing(dp(8));
        grid.setPadding(dp(16), dp(6), dp(16), dp(8));
        grid.setClipToPadding(false);
        grid.setVerticalScrollBarEnabled(false);
        grid.setStretchMode(GridView.STRETCH_COLUMN_WIDTH);
        grid.setSelector(android.R.color.transparent);
        homeAdapter = new AppGridAdapter();
        grid.setAdapter(homeAdapter);
        mainCol.addView(grid, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1.0f
        ));

        // C. Dock 正上方：iPhone 标志性迷你「🔍 搜索」液态毛玻璃胶囊（点击弹出全屏 Spotlight）
        LinearLayout pillRow = new LinearLayout(this);
        pillRow.setGravity(Gravity.CENTER);
        pillRow.setPadding(0, dp(4), 0, dp(10));

        TextView searchPill = new TextView(this);
        searchPill.setText("⌕  搜索");
        searchPill.setTextColor(Color.parseColor("#F5FFFFFF"));
        searchPill.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f);
        searchPill.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        searchPill.setGravity(Gravity.CENTER);
        searchPill.setPadding(dp(16), dp(6), dp(16), dp(6));
        searchPill.setBackground(new RealLiquidGlassDrawable(searchPill, dp(16), 0x32FFFFFF, 0x16FFFFFF));
        searchPill.setOnClickListener(v -> openSpotlight());
        pillRow.addView(searchPill);
        mainCol.addView(pillRow);

        // D. 底部 iOS 26 悬浮 Liquid Glass Dock 栏（真·光学模糊背景折射 + 镜面高光环）
        dockContainer = new LinearLayout(this);
        dockContainer.setOrientation(LinearLayout.HORIZONTAL);
        dockContainer.setGravity(Gravity.CENTER);
        dockContainer.setPadding(dp(12), dp(12), dp(12), dp(12));
        dockContainer.setBackground(new RealLiquidGlassDrawable(dockContainer, dp(32), 0x42FFFFFF, 0x1EFFFFFF));
        dockContainer.setElevation(dp(8));

        LinearLayout.LayoutParams dockLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
        );
        dockLp.setMargins(dp(16), 0, dp(16), dp(6));
        mainCol.addView(dockContainer, dockLp);

        // E. 全屏毛玻璃 Spotlight 搜索浮层（平时隐藏，点击迷你「搜索」胶囊平滑淡入）
        spotlightOverlay = buildSpotlightOverlay();
        spotlightOverlay.setVisibility(View.GONE);
        rootFrame.addView(spotlightOverlay, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
        ));

        return rootFrame;
    }

    private View buildCalendarGlassWidget() {
        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(16), dp(14), dp(16), dp(14));
        card.setBackground(new RealLiquidGlassDrawable(card, dp(24), 0x38FFFFFF, 0x16FFFFFF));
        card.setElevation(dp(6));

        calWeekdayView = new TextView(this);
        calWeekdayView.setTextColor(Color.parseColor("#FF6B6B"));
        calWeekdayView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        calWeekdayView.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
        card.addView(calWeekdayView);

        calDayView = new TextView(this);
        calDayView.setTextColor(Color.WHITE);
        calDayView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 44);
        calDayView.setTypeface(Typeface.create("sans-serif-light", Typeface.NORMAL));
        calDayView.setIncludeFontPadding(false);
        calDayView.setPadding(0, dp(2), 0, dp(6));
        card.addView(calDayView);

        View spacer = new View(this);
        card.addView(spacer, new LinearLayout.LayoutParams(1, 0, 1.0f));

        calMonthView = new TextView(this);
        calMonthView.setTextColor(Color.parseColor("#CCFFFFFF"));
        calMonthView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        card.addView(calMonthView);

        updateCalendarWidget();
        card.setOnClickListener(v -> launchByPackageHint("calendar"));
        return card;
    }

    private View buildClockBatteryGlassWidget() {
        FrameLayout card = new FrameLayout(this);
        card.setPadding(dp(12), dp(12), dp(12), dp(12));
        card.setBackground(new RealLiquidGlassDrawable(card, dp(24), 0x38FFFFFF, 0x16FFFFFF));
        card.setElevation(dp(6));

        clockWidgetView = new AnalogClockWidgetView(this);
        card.addView(clockWidgetView, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
        ));
        card.setOnClickListener(v -> launchByPackageHint("deskclock"));
        return card;
    }

    private void updateCalendarWidget() {
        if (calDayView == null) return;
        Date now = new Date();
        calWeekdayView.setText(new SimpleDateFormat("EEEE", Locale.CHINA).format(now));
        calDayView.setText(new SimpleDateFormat("d", Locale.CHINA).format(now));
        calMonthView.setText(new SimpleDateFormat("yyyy年M月 · 今日无日程", Locale.CHINA).format(now));
    }

    private FrameLayout buildSpotlightOverlay() {
        FrameLayout overlay = new FrameLayout(this);
        // 用真模糊壁纸铺满作为全屏毛玻璃背景
        ImageView blurBg = new ImageView(this);
        blurBg.setScaleType(ImageView.ScaleType.CENTER_CROP);
        blurBg.setImageBitmap(blurredWallpaper);
        overlay.addView(blurBg, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
        ));

        View darkVeil = new View(this);
        darkVeil.setBackgroundColor(Color.parseColor("#7706101C"));
        overlay.addView(darkVeil, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
        ));

        LinearLayout content = new LinearLayout(this);
        content.setOrientation(LinearLayout.VERTICAL);
        content.setPadding(dp(18), dp(52), dp(18), dp(60));

        LinearLayout topRow = new LinearLayout(this);
        topRow.setOrientation(LinearLayout.HORIZONTAL);
        topRow.setGravity(Gravity.CENTER_VERTICAL);

        spotlightInput = new EditText(this);
        spotlightInput.setHint("搜索本机应用...");
        spotlightInput.setHintTextColor(Color.parseColor("#AAE2F1FF"));
        spotlightInput.setTextColor(Color.WHITE);
        spotlightInput.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        spotlightInput.setSingleLine(true);
        spotlightInput.setPadding(dp(16), dp(11), dp(16), dp(11));
        spotlightInput.setBackground(new RealLiquidGlassDrawable(spotlightInput, dp(18), 0x42FFFFFF, 0x1EFFFFFF));
        spotlightInput.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) {
                filterSpotlight(s == null ? "" : s.toString());
            }
            @Override public void afterTextChanged(Editable s) {}
        });
        topRow.addView(spotlightInput, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f));

        TextView cancelBtn = new TextView(this);
        cancelBtn.setText("取消");
        cancelBtn.setTextColor(Color.WHITE);
        cancelBtn.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        cancelBtn.setPadding(dp(14), dp(8), dp(4), dp(8));
        cancelBtn.setOnClickListener(v -> closeSpotlight());
        topRow.addView(cancelBtn);

        content.addView(topRow);

        GridView searchGrid = new GridView(this);
        searchGrid.setNumColumns(4);
        searchGrid.setVerticalSpacing(dp(18));
        searchGrid.setHorizontalSpacing(dp(8));
        searchGrid.setPadding(0, dp(22), 0, dp(12));
        searchGrid.setSelector(android.R.color.transparent);
        searchAdapter = new SearchGridAdapter();
        searchGrid.setAdapter(searchAdapter);
        content.addView(searchGrid, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1.0f
        ));

        overlay.addView(content, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
        ));
        return overlay;
    }

    private void openSpotlight() {
        spotlightInput.setText("");
        filterSpotlight("");
        spotlightOverlay.setAlpha(0f);
        spotlightOverlay.setVisibility(View.VISIBLE);
        spotlightOverlay.animate().alpha(1f).setDuration(160).start();
        spotlightInput.requestFocus();
    }

    private void closeSpotlight() {
        InputMethodManager imm = (InputMethodManager) getSystemService(Context.INPUT_METHOD_SERVICE);
        if (imm != null) imm.hideSoftInputFromWindow(spotlightInput.getWindowToken(), 0);
        spotlightOverlay.animate().alpha(0f).setDuration(130).withEndAction(() ->
                spotlightOverlay.setVisibility(View.GONE)
        ).start();
    }

    private void filterSpotlight(String query) {
        String q = query.trim().toLowerCase(Locale.ROOT);
        searchApps.clear();
        for (AppEntry app : allApps) {
            if (q.isEmpty()
                    || app.label.toLowerCase(Locale.ROOT).contains(q)
                    || app.packageName.toLowerCase(Locale.ROOT).contains(q)) {
                searchApps.add(app);
            }
        }
        if (searchAdapter != null) searchAdapter.notifyDataSetChanged();
    }

    // MARK: - 3. 应用列表加载与 Dock 分配（Dock 内应用不在上方网格重复出现，严格复刻 iPhone 逻辑！）

    private void reloadApps() {
        PackageManager pm = getPackageManager();
        Intent mainIntent = new Intent(Intent.ACTION_MAIN, null);
        mainIntent.addCategory(Intent.CATEGORY_LAUNCHER);

        List<ResolveInfo> resolved = pm.queryIntentActivities(mainIntent, 0);
        allApps.clear();
        Set<String> seen = new HashSet<>();

        for (ResolveInfo ri : resolved) {
            String pkg = ri.activityInfo.packageName;
            if (pkg.equals(getPackageName()) || HIDDEN_PACKAGES.contains(pkg)) continue;
            if (seen.contains(pkg)) continue;
            seen.add(pkg);

            AppEntry entry = new AppEntry();
            entry.packageName = pkg;
            CharSequence lbl = ri.loadLabel(pm);
            entry.label = lbl != null ? lbl.toString() : pkg;
            entry.icon = ri.loadIcon(pm);
            int flags = ri.activityInfo.applicationInfo.flags;
            entry.isUserApp = (flags & android.content.pm.ApplicationInfo.FLAG_SYSTEM) == 0;
            allApps.add(entry);
        }

        Collections.sort(allApps, new Comparator<AppEntry>() {
            @Override
            public int compare(AppEntry a, AppEntry b) {
                if (a.isUserApp != b.isUserApp) return a.isUserApp ? -1 : 1;
                return a.label.compareToIgnoreCase(b.label);
            }
        });

        // 选取 4 个 iPhone 经典底部 Dock 应用（电话、信息、浏览器/相册、设置/相机）
        String[] preferredDockPkgs = new String[]{
                "com.android.dialer",
                "mark.via",
                "com.android.messaging",
                "com.android.camera2",
                "com.android.settings",
                "com.android.gallery3d"
        };

        List<AppEntry> dockApps = new ArrayList<>();
        Set<String> dockPkgSet = new HashSet<>();
        for (String target : preferredDockPkgs) {
            if (dockApps.size() >= 4) break;
            for (AppEntry app : allApps) {
                if (app.packageName.equals(target) && !dockPkgSet.contains(app.packageName)) {
                    dockApps.add(app);
                    dockPkgSet.add(app.packageName);
                    break;
                }
            }
        }
        for (AppEntry app : allApps) {
            if (dockApps.size() >= 4) break;
            if (!dockPkgSet.contains(app.packageName)) {
                dockApps.add(app);
                dockPkgSet.add(app.packageName);
            }
        }

        dockContainer.removeAllViews();
        for (AppEntry app : dockApps) {
            View item = createAppCell(app, false);
            dockContainer.addView(item, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f));
        }

        // 主屏平铺网格排除已在底部 Dock 的 4 个应用（避免重复，与真 iPhone 100% 一致！）
        homeApps.clear();
        for (AppEntry app : allApps) {
            if (!dockPkgSet.contains(app.packageName)) {
                homeApps.add(app);
            }
        }
        homeAdapter.notifyDataSetChanged();
        filterSpotlight(spotlightInput != null ? spotlightInput.getText().toString() : "");
    }

    private View createAppCell(final AppEntry app, boolean showLabel) {
        final LinearLayout cell = new LinearLayout(this);
        cell.setOrientation(LinearLayout.VERTICAL);
        cell.setGravity(Gravity.CENTER_HORIZONTAL);
        cell.setPadding(dp(2), dp(2), dp(2), dp(2));

        int iconPx = dp(60);
        ImageView iv = new ImageView(this);
        iv.setLayoutParams(new LinearLayout.LayoutParams(iconPx, iconPx));
        iv.setScaleType(ImageView.ScaleType.CENTER_CROP);
        iv.setImageDrawable(renderPolishedIcon(app, iconPx));
        iv.setElevation(dp(4));
        iv.setClipToOutline(true);
        iv.setOutlineProvider(new ViewOutlineProvider() {
            @Override
            public void getOutline(View view, Outline outline) {
                outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), dp(15));
            }
        });
        cell.addView(iv);

        if (showLabel) {
            TextView tv = new TextView(this);
            tv.setText(app.label);
            tv.setTextColor(Color.parseColor("#FAFFFFFF"));
            tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f);
            tv.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
            tv.setGravity(Gravity.CENTER);
            tv.setSingleLine(true);
            tv.setEllipsize(TextUtils.TruncateAt.END);
            tv.setShadowLayer(6f, 0f, 1.5f, Color.parseColor("#B0000000"));
            tv.setPadding(dp(2), dp(6), dp(2), 0);
            cell.addView(tv);
        }

        cell.setOnTouchListener((v, event) -> {
            if (event.getAction() == MotionEvent.ACTION_DOWN) {
                v.animate().scaleX(0.90f).scaleY(0.90f).setDuration(85).start();
            } else if (event.getAction() == MotionEvent.ACTION_UP || event.getAction() == MotionEvent.ACTION_CANCEL) {
                v.animate().scaleX(1.0f).scaleY(1.0f).setDuration(140).start();
            }
            return false;
        });

        cell.setOnClickListener(v -> {
            if (spotlightOverlay.getVisibility() == View.VISIBLE) closeSpotlight();
            launchApp(app);
        });
        cell.setOnLongClickListener(v -> {
            showAppMenu(app);
            return true;
        });

        return cell;
    }

    // MARK: - 4. 1:1 精绘 iPhone 原生系统图标 + 液态玻璃光学外圈

    private Drawable renderPolishedIcon(AppEntry app, int sizePx) {
        Bitmap bmp = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(bmp);
        float s = sizePx;

        if (!app.isUserApp && drawiPhoneSystemIcon(c, app.packageName, s)) {
            drawLiquidGlassIconRim(c, s);
            return new BitmapDrawable(getResources(), bmp);
        }

        try {
            c.drawColor(Color.WHITE);
            app.icon.setBounds(0, 0, sizePx, sizePx);
            app.icon.draw(c);
            drawLiquidGlassIconRim(c, s);
            return new BitmapDrawable(getResources(), bmp);
        } catch (Exception e) {
            return app.icon;
        }
    }

    private void drawLiquidGlassIconRim(Canvas c, float s) {
        Paint sheen = new Paint(Paint.ANTI_ALIAS_FLAG);
        sheen.setShader(new LinearGradient(0, 0, 0, s * 0.44f,
                Color.parseColor("#2AFFFFFF"), Color.TRANSPARENT, Shader.TileMode.CLAMP));
        c.drawRect(0, 0, s, s * 0.44f, sheen);

        Paint rim = new Paint(Paint.ANTI_ALIAS_FLAG);
        rim.setStyle(Paint.Style.STROKE);
        rim.setStrokeWidth(Math.max(2.2f, s * 0.026f));
        rim.setShader(new LinearGradient(0, 0, s, s,
                new int[]{Color.parseColor("#99FFFFFF"), Color.parseColor("#18FFFFFF"), Color.parseColor("#55BAE6FD")},
                new float[]{0f, 0.5f, 1f}, Shader.TileMode.CLAMP));
        float r = s * 0.25f;
        float pad = rim.getStrokeWidth() * 0.5f;
        c.drawRoundRect(new RectF(pad, pad, s - pad, s - pad), r, r, rim);
    }

    private boolean drawiPhoneSystemIcon(Canvas c, String pkg, float s) {
        Paint bg = new Paint(Paint.ANTI_ALIAS_FLAG);
        Paint fg = new Paint(Paint.ANTI_ALIAS_FLAG);
        fg.setColor(Color.WHITE);
        float cx = s * 0.5f;
        float cy = s * 0.5f;

        // 1. iPhone 电话：饱满绿渐变 + 优雅弯曲的苹果原生听筒剪影
        if (pkg.contains("dialer")) {
            bg.setShader(new LinearGradient(0, 0, 0, s, Color.parseColor("#65F078"), Color.parseColor("#22C55E"), Shader.TileMode.CLAMP));
            c.drawRect(0, 0, s, s, bg);
            fg.setColor(Color.WHITE);
            fg.setStyle(Paint.Style.FILL);
            Path handset = new Path();
            handset.moveTo(s * 0.30f, s * 0.21f);
            handset.cubicTo(s * 0.36f, s * 0.19f, s * 0.42f, s * 0.27f, s * 0.44f, s * 0.33f);
            handset.cubicTo(s * 0.45f, s * 0.37f, s * 0.41f, s * 0.41f, s * 0.38f, s * 0.44f);
            handset.cubicTo(s * 0.42f, s * 0.51f, s * 0.49f, s * 0.58f, s * 0.56f, s * 0.62f);
            handset.cubicTo(s * 0.59f, s * 0.59f, s * 0.63f, s * 0.55f, s * 0.67f, s * 0.56f);
            handset.cubicTo(s * 0.73f, s * 0.58f, s * 0.81f, s * 0.64f, s * 0.79f, s * 0.70f);
            handset.cubicTo(s * 0.77f, s * 0.78f, s * 0.68f, s * 0.82f, s * 0.60f, s * 0.80f);
            handset.cubicTo(s * 0.41f, s * 0.75f, s * 0.25f, s * 0.59f, s * 0.20f, s * 0.40f);
            handset.cubicTo(s * 0.18f, s * 0.32f, s * 0.22f, s * 0.23f, s * 0.30f, s * 0.21f);
            handset.close();
            c.drawPath(handset, fg);
            return true;
        }
        // 2. iPhone 信息：饱满绿渐变 + 精致实心气泡
        if (pkg.contains("messaging")) {
            bg.setShader(new LinearGradient(0, 0, 0, s, Color.parseColor("#67EE7B"), Color.parseColor("#1FC154"), Shader.TileMode.CLAMP));
            c.drawRect(0, 0, s, s, bg);
            c.drawOval(new RectF(s * 0.16f, s * 0.20f, s * 0.84f, s * 0.74f), fg);
            Path tail = new Path();
            tail.moveTo(s * 0.30f, s * 0.66f);
            tail.lineTo(s * 0.20f, s * 0.82f);
            tail.lineTo(s * 0.48f, s * 0.71f);
            tail.close();
            c.drawPath(tail, fg);
            return true;
        }
        // 3. iPhone 现代日历：纯白底 + 红色中文星期 + 超大纤细黑色日期（无红顶横条！）
        if (pkg.contains("calendar")) {
            bg.setShader(new LinearGradient(0, 0, 0, s, Color.WHITE, Color.parseColor("#F1F5F9"), Shader.TileMode.CLAMP));
            c.drawRect(0, 0, s, s, bg);
            Date now = new Date();
            Paint wk = new Paint(Paint.ANTI_ALIAS_FLAG);
            wk.setColor(Color.parseColor("#EF4444"));
            wk.setTextSize(s * 0.17f);
            wk.setTextAlign(Paint.Align.CENTER);
            wk.setTypeface(Typeface.create("sans-serif-medium", Typeface.BOLD));
            c.drawText(new SimpleDateFormat("EEE", Locale.CHINA).format(now), cx, s * 0.30f, wk);

            Paint day = new Paint(Paint.ANTI_ALIAS_FLAG);
            day.setColor(Color.parseColor("#111827"));
            day.setTextSize(s * 0.50f);
            day.setTextAlign(Paint.Align.CENTER);
            day.setTypeface(Typeface.create("sans-serif-light", Typeface.NORMAL));
            c.drawText(new SimpleDateFormat("d", Locale.CHINA).format(now), cx, s * 0.80f, day);
            return true;
        }
        // 4. iPhone 时钟：黑底 + 12 刻度白表盘 + 实时精准指针
        if (pkg.contains("deskclock")) {
            bg.setColor(Color.parseColor("#1C1C1E"));
            c.drawRect(0, 0, s, s, bg);
            fg.setColor(Color.WHITE);
            c.drawCircle(cx, cy, s * 0.42f, fg);
            Paint tick = new Paint(Paint.ANTI_ALIAS_FLAG);
            tick.setColor(Color.parseColor("#334155"));
            tick.setStrokeWidth(s * 0.022f);
            tick.setStrokeCap(Paint.Cap.ROUND);
            for (int i = 0; i < 12; i++) {
                double a = i * Math.PI / 6.0;
                float r1 = s * (i % 3 == 0 ? 0.31f : 0.34f);
                float r2 = s * 0.38f;
                c.drawLine(cx + (float) Math.sin(a) * r1, cy - (float) Math.cos(a) * r1,
                        cx + (float) Math.sin(a) * r2, cy - (float) Math.cos(a) * r2, tick);
            }
            Calendar cal = Calendar.getInstance();
            double hAng = ((cal.get(Calendar.HOUR) + cal.get(Calendar.MINUTE) / 60.0) * 30.0) * Math.PI / 180.0;
            double mAng = (cal.get(Calendar.MINUTE) * 6.0) * Math.PI / 180.0;
            Paint hand = new Paint(Paint.ANTI_ALIAS_FLAG);
            hand.setColor(Color.parseColor("#111827"));
            hand.setStrokeCap(Paint.Cap.ROUND);
            hand.setStrokeWidth(s * 0.042f);
            c.drawLine(cx, cy, cx + (float) Math.sin(hAng) * s * 0.20f, cy - (float) Math.cos(hAng) * s * 0.20f, hand);
            hand.setStrokeWidth(s * 0.032f);
            c.drawLine(cx, cy, cx + (float) Math.sin(mAng) * s * 0.30f, cy - (float) Math.cos(mAng) * s * 0.30f, hand);
            hand.setColor(Color.parseColor("#FF9500"));
            hand.setStrokeWidth(s * 0.018f);
            c.drawCircle(cx, cy, s * 0.036f, hand);
            return true;
        }
        // 5. iPhone 照片：8 瓣通透彩虹重叠花瓣
        if (pkg.contains("gallery")) {
            bg.setColor(Color.WHITE);
            c.drawRect(0, 0, s, s, bg);
            int[] cols = new int[]{
                    0xD8FF9500, 0xD8FFCC00, 0xD88CE000, 0xD834C759,
                    0xD832ADE6, 0xD8007AFF, 0xD8AF52DE, 0xD8FF2D55
            };
            Paint petal = new Paint(Paint.ANTI_ALIAS_FLAG);
            petal.setXfermode(new PorterDuffXfermode(PorterDuff.Mode.MULTIPLY));
            for (int i = 0; i < 8; i++) {
                c.save();
                c.rotate(i * 45f, cx, cy);
                petal.setColor(cols[i]);
                c.drawRoundRect(new RectF(cx - s * 0.095f, s * 0.13f, cx + s * 0.095f, cy - s * 0.01f), s * 0.095f, s * 0.095f, petal);
                c.restore();
            }
            return true;
        }
        // 6. iPhone 相机：拉丝浅银灰底 + 黑色机身 + 多环蓝紫镀膜镜头 + 橙色闪光小点
        if (pkg.contains("camera")) {
            bg.setShader(new LinearGradient(0, 0, 0, s, Color.parseColor("#E5E7EB"), Color.parseColor("#9CA3AF"), Shader.TileMode.CLAMP));
            c.drawRect(0, 0, s, s, bg);
            Paint body = new Paint(Paint.ANTI_ALIAS_FLAG);
            body.setColor(Color.parseColor("#1F2937"));
            c.drawRoundRect(new RectF(s * 0.15f, s * 0.30f, s * 0.85f, s * 0.77f), s * 0.10f, s * 0.10f, body);
            Path topBump = new Path();
            topBump.moveTo(s * 0.32f, s * 0.32f);
            topBump.lineTo(s * 0.38f, s * 0.21f);
            topBump.lineTo(s * 0.62f, s * 0.21f);
            topBump.lineTo(s * 0.68f, s * 0.32f);
            topBump.close();
            c.drawPath(topBump, body);
            Paint ring = new Paint(Paint.ANTI_ALIAS_FLAG);
            ring.setColor(Color.parseColor("#9CA3AF"));
            ring.setStyle(Paint.Style.STROKE);
            ring.setStrokeWidth(s * 0.032f);
            c.drawCircle(cx, s * 0.535f, s * 0.16f, ring);
            Paint glass = new Paint(Paint.ANTI_ALIAS_FLAG);
            glass.setShader(new RadialGradient(cx - s * 0.04f, s * 0.49f, s * 0.15f,
                    new int[]{Color.parseColor("#60A5FA"), Color.parseColor("#1E3A8A"), Color.parseColor("#020617")},
                    null, Shader.TileMode.CLAMP));
            c.drawCircle(cx, s * 0.535f, s * 0.135f, glass);
            Paint dot = new Paint(Paint.ANTI_ALIAS_FLAG);
            dot.setColor(Color.parseColor("#FACC15"));
            c.drawCircle(s * 0.73f, s * 0.40f, s * 0.03f, dot);
            return true;
        }
        // 7. iPhone 设置：金属银灰渐变底 + 精密双环齿轮
        if (pkg.contains("settings")) {
            bg.setShader(new LinearGradient(0, 0, 0, s, Color.parseColor("#D1D5DB"), Color.parseColor("#6B7280"), Shader.TileMode.CLAMP));
            c.drawRect(0, 0, s, s, bg);
            Paint gear = new Paint(Paint.ANTI_ALIAS_FLAG);
            gear.setColor(Color.parseColor("#374151"));
            gear.setStyle(Paint.Style.STROKE);
            gear.setStrokeWidth(s * 0.075f);
            c.drawCircle(cx, cy, s * 0.28f, gear);
            gear.setStrokeWidth(s * 0.055f);
            for (int i = 0; i < 12; i++) {
                double a = i * Math.PI / 6.0;
                c.drawLine(cx + (float) Math.cos(a) * s * 0.29f, cy + (float) Math.sin(a) * s * 0.29f,
                        cx + (float) Math.cos(a) * s * 0.39f, cy + (float) Math.sin(a) * s * 0.39f, gear);
            }
            Paint inner = new Paint(Paint.ANTI_ALIAS_FLAG);
            inner.setColor(Color.parseColor("#1F2937"));
            c.drawCircle(cx, cy, s * 0.13f, inner);
            inner.setColor(Color.parseColor("#D1D5DB"));
            c.drawCircle(cx, cy, s * 0.07f, inner);
            return true;
        }
        // 8. iPhone 文件：纯白底 + 天蓝苹果文件夹
        if (pkg.contains("documentsui")) {
            bg.setColor(Color.WHITE);
            c.drawRect(0, 0, s, s, bg);
            Paint tab = new Paint(Paint.ANTI_ALIAS_FLAG);
            tab.setColor(Color.parseColor("#1D8CF8"));
            c.drawRoundRect(new RectF(s * 0.15f, s * 0.23f, s * 0.46f, s * 0.42f), s * 0.07f, s * 0.07f, tab);
            Paint body = new Paint(Paint.ANTI_ALIAS_FLAG);
            body.setShader(new LinearGradient(0, s * 0.30f, 0, s * 0.78f, Color.parseColor("#54B7FF"), Color.parseColor("#007AFF"), Shader.TileMode.CLAMP));
            c.drawRoundRect(new RectF(s * 0.15f, s * 0.31f, s * 0.85f, s * 0.77f), s * 0.09f, s * 0.09f, body);
            return true;
        }
        // 9. iPhone 通讯录
        if (pkg.contains("contacts")) {
            bg.setShader(new LinearGradient(0, 0, 0, s, Color.parseColor("#F8FAFC"), Color.parseColor("#CBD5E1"), Shader.TileMode.CLAMP));
            c.drawRect(0, 0, s, s, bg);
            Paint sil = new Paint(Paint.ANTI_ALIAS_FLAG);
            sil.setColor(Color.parseColor("#64748B"));
            c.drawCircle(cx, s * 0.38f, s * 0.15f, sil);
            c.drawArc(new RectF(s * 0.21f, s * 0.56f, s * 0.79f, s * 0.96f), 180, 180, true, sil);
            return true;
        }
        return false;
    }

    private void launchByPackageHint(String hint) {
        for (AppEntry app : allApps) {
            if (app.packageName.contains(hint)) {
                launchApp(app);
                return;
            }
        }
    }

    private void launchApp(AppEntry app) {
        // 点击系统「设置」时，优先打开我们 1:1 复刻的苹果 iOS 风格设置页！
        if (app.packageName.equals("com.android.settings")) {
            startActivity(new Intent(this, IosSettingsActivity.class));
            return;
        }
        try {
            Intent intent = getPackageManager().getLaunchIntentForPackage(app.packageName);
            if (intent != null) {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                startActivity(intent);
            }
        } catch (Exception e) {
            Toast.makeText(this, "无法启动 " + app.label, Toast.LENGTH_SHORT).show();
        }
    }

    private void showAppMenu(final AppEntry app) {
        List<String> options = new ArrayList<>();
        options.add("打开 " + app.label);
        options.add("应用信息与权限");
        if (app.isUserApp) options.add("卸载应用");
        new AlertDialog.Builder(this)
                .setTitle(app.label)
                .setItems(options.toArray(new String[0]), (dialog, which) -> {
                    if (which == 0) {
                        launchApp(app);
                    } else if (which == 1) {
                        Intent i = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS);
                        i.setData(Uri.parse("package:" + app.packageName));
                        startActivity(i);
                    } else if (which == 2 && app.isUserApp) {
                        Intent i = new Intent(Intent.ACTION_DELETE);
                        i.setData(Uri.parse("package:" + app.packageName));
                        startActivity(i);
                    }
                })
                .show();
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private class AppGridAdapter extends BaseAdapter {
        @Override public int getCount() { return homeApps.size(); }
        @Override public Object getItem(int position) { return homeApps.get(position); }
        @Override public long getItemId(int position) { return position; }
        @Override public View getView(int position, View convertView, ViewGroup parent) {
            return createAppCell(homeApps.get(position), true);
        }
    }

    private class SearchGridAdapter extends BaseAdapter {
        @Override public int getCount() { return searchApps.size(); }
        @Override public Object getItem(int position) { return searchApps.get(position); }
        @Override public long getItemId(int position) { return position; }
        @Override public View getView(int position, View convertView, ViewGroup parent) {
            return createAppCell(searchApps.get(position), true);
        }
    }

    // MARK: - 5. 真·光学模糊折射 Liquid Glass 绘制器（按屏幕绝对坐标精确折射模糊壁纸）

    private class RealLiquidGlassDrawable extends Drawable {
        private final View hostView;
        private final float radius;
        private final int topTint;
        private final int bottomTint;
        private final Paint bmpPaint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
        private final Paint tintPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint sheenPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint rimPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final int[] loc = new int[2];

        RealLiquidGlassDrawable(View hostView, float radius, int topTint, int bottomTint) {
            this.hostView = hostView;
            this.radius = radius;
            this.topTint = topTint;
            this.bottomTint = bottomTint;
            rimPaint.setStyle(Paint.Style.STROKE);
        }

        @Override
        public void draw(Canvas canvas) {
            Rect b = getBounds();
            if (b.width() <= 0 || b.height() <= 0) return;
            RectF rect = new RectF(b.left + 1.5f, b.top + 1.5f, b.right - 1.5f, b.bottom - 1.5f);

            canvas.save();
            Path clip = new Path();
            clip.addRoundRect(rect, radius, radius, Path.Direction.CW);
            canvas.clipPath(clip);

            // 1. 精准裁剪绘制该视图背后坐标对应的真高斯模糊壁纸（Real Backdrop Blur）
            if (blurredWallpaper != null) {
                hostView.getLocationInWindow(loc);
                DisplayMetrics dm = getResources().getDisplayMetrics();
                float sx = (float) blurredWallpaper.getWidth() / Math.max(1, dm.widthPixels);
                float sy = (float) blurredWallpaper.getHeight() / Math.max(1, dm.heightPixels);
                int srcL = Math.max(0, Math.round(loc[0] * sx));
                int srcT = Math.max(0, Math.round(loc[1] * sy));
                int srcR = Math.min(blurredWallpaper.getWidth(), Math.round((loc[0] + b.width()) * sx));
                int srcB = Math.min(blurredWallpaper.getHeight(), Math.round((loc[1] + b.height()) * sy));
                if (srcR > srcL && srcB > srcT) {
                    canvas.drawBitmap(blurredWallpaper, new Rect(srcL, srcT, srcR, srcB), rect, bmpPaint);
                }
            }

            // 2. 液态通透白纱渐变叠加
            tintPaint.setShader(new LinearGradient(rect.left, rect.top, rect.right, rect.bottom,
                    topTint, bottomTint, Shader.TileMode.CLAMP));
            canvas.drawRect(rect, tintPaint);

            // 3. 苹果 Liquid Glass 标志性顶部液态反光弧
            sheenPaint.setShader(new LinearGradient(0, rect.top, 0, rect.top + rect.height() * 0.45f,
                    Color.parseColor("#44FFFFFF"), Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawRect(rect.left, rect.top, rect.right, rect.top + rect.height() * 0.45f, sheenPaint);
            canvas.restore();

            // 4. 斜向光学折射镜面双色边框 (Specular Rim Light)
            rimPaint.setStrokeWidth(2.8f);
            rimPaint.setShader(new LinearGradient(rect.left, rect.top, rect.right, rect.bottom,
                    new int[]{
                            Color.parseColor("#E6FFFFFF"),
                            Color.parseColor("#2AFFFFFF"),
                            Color.parseColor("#88BAE6FD")
                    },
                    new float[]{0f, 0.48f, 1f}, Shader.TileMode.CLAMP));
            canvas.drawRoundRect(rect, radius, radius, rimPaint);
        }

        @Override public void setAlpha(int alpha) {}
        @Override public void setColorFilter(ColorFilter colorFilter) {}
        @Override public int getOpacity() { return PixelFormat.TRANSLUCENT; }
    }

    // MARK: - 6. iOS 2×2 实时模拟表盘 + 电量环液态玻璃小组件

    private class AnalogClockWidgetView extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);

        AnalogClockWidgetView(Context ctx) {
            super(ctx);
        }

        @Override
        protected void onDraw(Canvas c) {
            super.onDraw(c);
            float w = getWidth();
            float h = getHeight();
            float s = Math.min(w, h);
            float cx = w * 0.5f;
            float cy = h * 0.5f;
            float r = s * 0.44f;

            // 通透深色玻璃表盘底
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(Color.parseColor("#5509111E"));
            c.drawCircle(cx, cy, r, paint);

            // 12 刻度
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeCap(Paint.Cap.ROUND);
            for (int i = 0; i < 12; i++) {
                double a = i * Math.PI / 6.0;
                boolean major = (i % 3 == 0);
                paint.setColor(major ? Color.WHITE : Color.parseColor("#88FFFFFF"));
                paint.setStrokeWidth(major ? dp(2) : dp(1));
                float r1 = r * (major ? 0.78f : 0.84f);
                float r2 = r * 0.92f;
                c.drawLine(cx + (float) Math.sin(a) * r1, cy - (float) Math.cos(a) * r1,
                        cx + (float) Math.sin(a) * r2, cy - (float) Math.cos(a) * r2, paint);
            }

            // 实时时/分/秒针
            Calendar cal = Calendar.getInstance();
            int sec = cal.get(Calendar.SECOND);
            int min = cal.get(Calendar.MINUTE);
            int hr = cal.get(Calendar.HOUR);
            double hAng = ((hr + min / 60.0) * 30.0) * Math.PI / 180.0;
            double mAng = ((min + sec / 60.0) * 6.0) * Math.PI / 180.0;
            double sAng = (sec * 6.0) * Math.PI / 180.0;

            paint.setColor(Color.WHITE);
            paint.setStrokeWidth(dp(3));
            c.drawLine(cx, cy, cx + (float) Math.sin(hAng) * r * 0.48f, cy - (float) Math.cos(hAng) * r * 0.48f, paint);

            paint.setStrokeWidth(dp(2));
            c.drawLine(cx, cy, cx + (float) Math.sin(mAng) * r * 0.68f, cy - (float) Math.cos(mAng) * r * 0.68f, paint);

            paint.setColor(Color.parseColor("#FF9500"));
            paint.setStrokeWidth(dp(1));
            c.drawLine(cx - (float) Math.sin(sAng) * r * 0.16f, cy + (float) Math.cos(sAng) * r * 0.16f,
                    cx + (float) Math.sin(sAng) * r * 0.76f, cy - (float) Math.cos(sAng) * r * 0.76f, paint);

            paint.setStyle(Paint.Style.FILL);
            c.drawCircle(cx, cy, dp(3), paint);

            // 右下角精致电量圆环小徽章
            BatteryManager bm = (BatteryManager) getContext().getSystemService(BATTERY_SERVICE);
            int pct = bm != null ? bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) : 100;
            if (pct <= 0 || pct > 100) pct = 100;
            paint.setColor(Color.parseColor("#AAFFFFFF"));
            paint.setTextSize(dp(10));
            paint.setTextAlign(Paint.Align.CENTER);
            c.drawText(pct + "%", cx, cy + r * 0.56f, paint);
        }
    }
}
