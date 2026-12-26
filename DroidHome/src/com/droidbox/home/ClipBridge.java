package com.droidbox.home;

import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

/**
 * 极轻量 Android 10~17 通用剪贴板写入桥（纯反射，零 android.jar 编译依赖）
 * 配合 `adb shell CLASSPATH=/data/local/tmp/clip_bridge.dex app_process / com.droidbox.home.ClipBridge <base64_utf8>`
 * 解决 Android 原生 `adb shell input text` 无法输入中文/Emoji，以及 Android 17 缺少 `cmd clipboard` 的问题。
 */
public final class ClipBridge {
    public static void main(String[] args) throws Exception {
        if (args == null || args.length == 0 || args[0].isEmpty()) {
            System.err.println("Usage: ClipBridge <base64_utf8_text>");
            System.exit(2);
        }
        String text = new String(Base64.getDecoder().decode(args[0]), StandardCharsets.UTF_8);

        Class<?> serviceManager = Class.forName("android.os.ServiceManager");
        Method getService = serviceManager.getDeclaredMethod("getService", String.class);
        Object binder = getService.invoke(null, "clipboard");
        if (binder == null) {
            throw new IllegalStateException("Clipboard service binder is null");
        }

        Class<?> stubClass = Class.forName("android.content.IClipboard$Stub");
        Class<?> iBinderClass = Class.forName("android.os.IBinder");
        Method asInterface = stubClass.getDeclaredMethod("asInterface", iBinderClass);
        Object clipboard = asInterface.invoke(null, binder);

        Class<?> clipDataClass = Class.forName("android.content.ClipData");
        Method newPlainText = clipDataClass.getDeclaredMethod("newPlainText", CharSequence.class, CharSequence.class);
        Object clipData = newPlainText.invoke(null, "DroidBox", text);

        // 兼容 Android 10~17 不同版本的 IClipboard.setPrimaryClip 签名
        String pkg = "com.android.shell";
        for (Method m : clipboard.getClass().getMethods()) {
            if (!"setPrimaryClip".equals(m.getName())) continue;
            Class<?>[] params = m.getParameterTypes();
            try {
                if (params.length == 2) {
                    m.invoke(clipboard, clipData, pkg);
                    System.out.println("CLIP_OK");
                    return;
                } else if (params.length == 3) {
                    m.invoke(clipboard, clipData, pkg, 0);
                    System.out.println("CLIP_OK");
                    return;
                } else if (params.length == 4) {
                    // Android 12~13: (ClipData, String pkg, String attributionTag, int userId)
                    m.invoke(clipboard, clipData, pkg, null, 0);
                    System.out.println("CLIP_OK");
                    return;
                } else if (params.length == 5) {
                    // Android 14~17: (ClipData, String pkg, String attributionTag, int userId, int deviceId)
                    m.invoke(clipboard, clipData, pkg, null, 0, 0);
                    System.out.println("CLIP_OK");
                    return;
                } else if (params.length == 6) {
                    m.invoke(clipboard, clipData, pkg, null, 0, 0, true);
                    System.out.println("CLIP_OK");
                    return;
                }
            } catch (Throwable ignored) {
                // 尝试下一个重载签名
            }
        }
        throw new IllegalStateException("No matching setPrimaryClip overload succeeded");
    }
}
