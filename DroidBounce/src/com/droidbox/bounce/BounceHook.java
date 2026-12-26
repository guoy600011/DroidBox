package com.droidbox.bounce;

import android.graphics.Canvas;
import android.widget.EdgeEffect;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.XposedHelpers;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

/**
 * DroidBounce v1.2 — 纯净化零副作用版（彻底消除 Android 12~17 边缘像素拉伸畸变）
 * 仅在底层 EdgeEffect 渲染层屏蔽 Stretch 拉伸变形，完全不干扰任何 App 的嵌套滚动、折叠标题与触摸分发。
 */
public class BounceHook implements IXposedHookLoadPackage {

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) {
        if (lpparam == null || "android".equals(lpparam.packageName)) return;

        try {
            XposedHelpers.findAndHookMethod(EdgeEffect.class, "draw", Canvas.class, new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    param.setResult(Boolean.FALSE);
                }
            });

            XposedHelpers.findAndHookMethod(EdgeEffect.class, "onPullDistance", float.class, float.class, new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    param.setResult(0f);
                }
            });

            XposedHelpers.findAndHookMethod(EdgeEffect.class, "onPull", float.class, float.class, new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    param.setResult(null);
                }
            });

            XposedHelpers.findAndHookMethod(EdgeEffect.class, "onPull", float.class, new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    param.setResult(null);
                }
            });

            XposedHelpers.findAndHookMethod(EdgeEffect.class, "onAbsorb", int.class, new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    param.setResult(null);
                }
            });

            XposedHelpers.findAndHookMethod(EdgeEffect.class, "getDistance", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    param.setResult(0f);
                }
            });
        } catch (Throwable t) {
            XposedBridge.log("DroidBounce EdgeEffect hook err: " + t.getMessage());
        }
    }
}
