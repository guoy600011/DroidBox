package com.droidbox.home;

import java.lang.reflect.Array;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.Random;

/**
 * 免 Root 拟人化触控注入桥（纯反射，零 android.jar 依赖，兼容 Android 10~17 真机与虚拟机）
 * 相比原生 `adb shell input tap/swipe`：
 * 1. 自动绑定设备真实物理触摸屏 InputDevice ID（告别暴露机器人的 deviceId = -1）
 * 2. 注入完整 TOOL_TYPE_FINGER 指针属性：动态压感曲线 (pressure)、手指接触椭圆 (touchMajor/touchMinor) 与接触角
 * 3. 点击带自然按压驻留 (60~145ms) 与指尖微抖 (micro-tremor)；滑动走三次贝塞尔弧线 + 缓入缓出变速采样 (60~90Hz)
 */
public final class TouchBridge {
    private static final int ACTION_DOWN = 0;
    private static final int ACTION_UP = 1;
    private static final int ACTION_MOVE = 2;
    private static final int TOOL_TYPE_FINGER = 1;
    private static final int SOURCE_TOUCHSCREEN = 0x1002;
    private static final int INJECT_ASYNC = 0;
    private static final int INJECT_WAIT_FOR_FINISH = 2;

    private static final Random RNG = new Random();

    public static void main(String[] args) throws Exception {
        if (args == null || args.length == 0) {
            System.err.println("Usage: TouchBridge info | tap <x> <y> [dwellMs] | swipe <x1> <y1> <x2> <y2> [durationMs]");
            System.exit(2);
        }

        Object inputManager = resolveInputManager();
        Method injectMethod = findInjectMethod(inputManager.getClass());
        TouchDeviceInfo devInfo = findRealTouchDevice(inputManager);

        String cmd = args[0].trim().toLowerCase();
        if ("info".equals(cmd)) {
            System.out.println("TOUCH_INFO deviceId=" + devInfo.id + " name=" + devInfo.name + " sources=" + devInfo.sources);
            return;
        }

        if ("tap".equals(cmd) && args.length >= 3) {
            float x = Float.parseFloat(args[1]);
            float y = Float.parseFloat(args[2]);
            int dwellMs = args.length >= 4 ? Integer.parseInt(args[3]) : (65 + RNG.nextInt(78));
            dwellMs = Math.max(35, Math.min(dwellMs, 5000));
            performHumanTap(inputManager, injectMethod, devInfo.id, x, y, dwellMs);
            System.out.printf("TOUCH_OK mode=tap deviceId=%d x=%.1f y=%.1f dwellMs=%d%n", devInfo.id, x, y, dwellMs);
            return;
        }

        if ("swipe".equals(cmd) && args.length >= 5) {
            float x1 = Float.parseFloat(args[1]);
            float y1 = Float.parseFloat(args[2]);
            float x2 = Float.parseFloat(args[3]);
            float y2 = Float.parseFloat(args[4]);
            int durationMs = args.length >= 6 ? Integer.parseInt(args[5]) : (260 + RNG.nextInt(190));
            durationMs = Math.max(90, Math.min(durationMs, 4000));
            int steps = performHumanSwipe(inputManager, injectMethod, devInfo.id, x1, y1, x2, y2, durationMs);
            System.out.printf("TOUCH_OK mode=swipe deviceId=%d steps=%d durationMs=%d%n", devInfo.id, steps, durationMs);
            return;
        }

        System.err.println("Invalid arguments");
        System.exit(2);
    }

    private static final class TouchDeviceInfo {
        final int id;
        final String name;
        final int sources;

        TouchDeviceInfo(int id, String name, int sources) {
            this.id = id;
            this.name = name;
            this.sources = sources;
        }
    }

    private static Object resolveInputManager() throws Exception {
        // Android 14+ (API 34~37+) 使用 InputManagerGlobal.getInstance()
        try {
            Class<?> globalCls = Class.forName("android.hardware.input.InputManagerGlobal");
            Method getInst = globalCls.getMethod("getInstance");
            Object inst = getInst.invoke(null);
            if (inst != null) return inst;
        } catch (Throwable ignored) {
        }
        // Android 10~13 使用 InputManager.getInstance()
        Class<?> imCls = Class.forName("android.hardware.input.InputManager");
        Method getInst = imCls.getMethod("getInstance");
        Object inst = getInst.invoke(null);
        if (inst == null) {
            throw new IllegalStateException("InputManager instance is null");
        }
        return inst;
    }

    private static Method findInjectMethod(Class<?> imClass) throws NoSuchMethodException {
        Class<?> inputEventCls;
        try {
            inputEventCls = Class.forName("android.view.InputEvent");
        } catch (ClassNotFoundException e) {
            throw new NoSuchMethodException("InputEvent class missing");
        }
        try {
            return imClass.getMethod("injectInputEvent", inputEventCls, int.class);
        } catch (NoSuchMethodException e) {
            // 某些 ROM 上可能是隐藏重载，遍历兜底
            for (Method m : imClass.getMethods()) {
                if ("injectInputEvent".equals(m.getName()) && m.getParameterTypes().length == 2) {
                    return m;
                }
            }
            throw e;
        }
    }

    private static TouchDeviceInfo findRealTouchDevice(Object inputManager) {
        try {
            Method getIds = inputManager.getClass().getMethod("getInputDeviceIds");
            Method getDev = inputManager.getClass().getMethod("getInputDevice", int.class);
            int[] ids = (int[]) getIds.invoke(inputManager);
            if (ids != null) {
                TouchDeviceInfo fallback = null;
                for (int id : ids) {
                    if (id <= 0) continue;
                    Object dev = getDev.invoke(inputManager, id);
                    if (dev == null) continue;
                    int sources = (Integer) dev.getClass().getMethod("getSources").invoke(dev);
                    if ((sources & SOURCE_TOUCHSCREEN) != SOURCE_TOUCHSCREEN) continue;

                    String name = String.valueOf(dev.getClass().getMethod("getName").invoke(dev));
                    boolean isVirtual = false;
                    try {
                        isVirtual = (Boolean) dev.getClass().getMethod("isVirtual").invoke(dev);
                    } catch (Throwable ignored) {
                    }
                    TouchDeviceInfo info = new TouchDeviceInfo(id, name, sources);
                    if (!isVirtual) {
                        return info;
                    }
                    if (fallback == null) {
                        fallback = info;
                    }
                }
                if (fallback != null) return fallback;
            }
        } catch (Throwable ignored) {
        }
        // 极端兜底：至少避免 -1
        return new TouchDeviceInfo(1, "touchscreen_fallback", SOURCE_TOUCHSCREEN);
    }

    private static long uptimeMillis() throws Exception {
        Class<?> clockCls = Class.forName("android.os.SystemClock");
        return (Long) clockCls.getMethod("uptimeMillis").invoke(null);
    }

    private static void performHumanTap(
        Object inputManager,
        Method injectMethod,
        int deviceId,
        float x,
        float y,
        int dwellMs
    ) throws Exception {
        long downTime = uptimeMillis();
        float baseMajor = 48f + RNG.nextFloat() * 34f;
        float minorRatio = 0.74f + RNG.nextFloat() * 0.18f;
        float orient = (RNG.nextFloat() - 0.5f) * 0.6f;

        // 1. ACTION_DOWN：轻触屏幕起始压感
        float downPressure = 0.30f + RNG.nextFloat() * 0.16f;
        injectTouch(inputManager, injectMethod, downTime, downTime, ACTION_DOWN,
            x, y, downPressure, baseMajor * 0.88f, baseMajor * 0.88f * minorRatio, orient, deviceId, INJECT_ASYNC);

        // 2. 接触驻留期间模拟指尖压实与 1~3 次微抖（真实电容屏高频采样特征）
        int microMoves = dwellMs >= 250 ? Math.min(12, Math.max(3, dwellMs / 65)) : (1 + RNG.nextInt(3));
        float curX = x;
        float curY = y;
        long targetUpTime = downTime + dwellMs;

        for (int i = 1; i <= microMoves; i++) {
            float progress = (float) i / (float) (microMoves + 1);
            long nextSleepTarget = downTime + (long) (dwellMs * progress);
            long now = uptimeMillis();
            if (nextSleepTarget > now) {
                Thread.sleep(nextSleepTarget - now);
            }
            curX += (float) (RNG.nextGaussian() * 0.45);
            curY += (float) (RNG.nextGaussian() * 0.45);
            // 中段指腹压实，压力与接触面积略增大
            float midPressure = 0.52f + (float) Math.sin(progress * Math.PI) * 0.24f + RNG.nextFloat() * 0.06f;
            float midMajor = baseMajor * (0.96f + 0.10f * (float) Math.sin(progress * Math.PI));
            injectTouch(inputManager, injectMethod, downTime, uptimeMillis(), ACTION_MOVE,
                curX, curY, midPressure, midMajor, midMajor * minorRatio, orient, deviceId, INJECT_ASYNC);
        }

        long now = uptimeMillis();
        if (targetUpTime > now) {
            Thread.sleep(targetUpTime - now);
        }

        // 3. ACTION_UP：抬手离屏，压感回落
        float upPressure = 0.16f + RNG.nextFloat() * 0.12f;
        injectTouch(inputManager, injectMethod, downTime, uptimeMillis(), ACTION_UP,
            curX, curY, upPressure, baseMajor * 0.82f, baseMajor * 0.82f * minorRatio, orient, deviceId, INJECT_WAIT_FOR_FINISH);
    }

    private static int performHumanSwipe(
        Object inputManager,
        Method injectMethod,
        int deviceId,
        float x1,
        float y1,
        float x2,
        float y2,
        int durationMs
    ) throws Exception {
        float dx = x2 - x1;
        float dy = y2 - y1;
        float dist = (float) Math.hypot(dx, dy);
        if (dist < 1f) {
            performHumanTap(inputManager, injectMethod, deviceId, x1, y1, durationMs);
            return 1;
        }

        // 计算垂直于滑动方向的法向量，构造自然拇指弧线（三次贝塞尔控制点）
        float nx = -dy / dist;
        float ny = dx / dist;
        float arcSign = RNG.nextBoolean() ? 1f : -1f;
        float arcAmp = Math.min(54f, Math.max(10f, dist * (0.05f + RNG.nextFloat() * 0.09f))) * arcSign;

        float t1 = 0.24f + RNG.nextFloat() * 0.14f;
        float t2 = 0.64f + RNG.nextFloat() * 0.16f;
        float cx1 = x1 + dx * t1 + nx * arcAmp * (0.75f + RNG.nextFloat() * 0.4f);
        float cy1 = y1 + dy * t1 + ny * arcAmp * (0.75f + RNG.nextFloat() * 0.4f);
        float cx2 = x1 + dx * t2 + nx * arcAmp * (0.55f + RNG.nextFloat() * 0.4f);
        float cy2 = y1 + dy * t2 + ny * arcAmp * (0.55f + RNG.nextFloat() * 0.4f);

        float baseMajor = 52f + RNG.nextFloat() * 34f;
        float minorRatio = 0.72f + RNG.nextFloat() * 0.20f;
        float orient = (float) Math.atan2(dy, dx) * 0.15f + (RNG.nextFloat() - 0.5f) * 0.35f;

        // 采样频率约 65~85Hz（每步 ~12~15ms）
        int steps = Math.max(10, Math.min(60, Math.round(durationMs / (12.5f + RNG.nextFloat() * 3.0f))));
        long downTime = uptimeMillis();

        // 1. 起点按下
        injectTouch(inputManager, injectMethod, downTime, downTime, ACTION_DOWN,
            x1, y1, 0.34f + RNG.nextFloat() * 0.14f, baseMajor * 0.90f, baseMajor * 0.90f * minorRatio, orient, deviceId, INJECT_ASYNC);

        float lastX = x1;
        float lastY = y1;

        // 2. 沿贝塞尔曲线以缓入缓出速度模型推进
        for (int i = 1; i <= steps; i++) {
            float u = (float) i / (float) steps;
            // 非对称缓动曲线：起步稍缓 -> 中段加速 -> 末尾柔和减速停稳
            float eased = (float) (0.5 - 0.5 * Math.cos(Math.PI * Math.pow(u, 0.92)));
            float oneMinus = 1f - eased;
            float bx = oneMinus * oneMinus * oneMinus * x1
                + 3f * oneMinus * oneMinus * eased * cx1
                + 3f * oneMinus * eased * eased * cx2
                + eased * eased * eased * x2;
            float by = oneMinus * oneMinus * oneMinus * y1
                + 3f * oneMinus * oneMinus * eased * cy1
                + 3f * oneMinus * eased * eased * cy2
                + eased * eased * eased * y2;

            // 中段附加微小手部抖动，起止端点收敛
            float jitterScale = (float) Math.sin(u * Math.PI);
            lastX = bx + (float) (RNG.nextGaussian() * 1.15 * jitterScale);
            lastY = by + (float) (RNG.nextGaussian() * 1.15 * jitterScale);

            long targetTime = downTime + (long) (durationMs * u);
            long now = uptimeMillis();
            if (targetTime > now) {
                Thread.sleep(targetTime - now);
            }

            float pressure = 0.45f + 0.32f * jitterScale + RNG.nextFloat() * 0.06f;
            float major = baseMajor * (0.94f + 0.12f * jitterScale);
            injectTouch(inputManager, injectMethod, downTime, uptimeMillis(), ACTION_MOVE,
                lastX, lastY, pressure, major, major * minorRatio, orient, deviceId, INJECT_ASYNC);
        }

        // 3. 抬手前极短自然停顿（8~22ms）
        Thread.sleep(8 + RNG.nextInt(15));
        injectTouch(inputManager, injectMethod, downTime, uptimeMillis(), ACTION_UP,
            lastX, lastY, 0.18f + RNG.nextFloat() * 0.10f, baseMajor * 0.80f, baseMajor * 0.80f * minorRatio, orient, deviceId, INJECT_WAIT_FOR_FINISH);
        return steps;
    }

    private static void injectTouch(
        Object inputManager,
        Method injectMethod,
        long downTime,
        long eventTime,
        int action,
        float x,
        float y,
        float pressure,
        float touchMajor,
        float touchMinor,
        float orientation,
        int deviceId,
        int mode
    ) throws Exception {
        Class<?> motionEventCls = Class.forName("android.view.MotionEvent");
        Class<?> propsCls = Class.forName("android.view.MotionEvent$PointerProperties");
        Class<?> coordsCls = Class.forName("android.view.MotionEvent$PointerCoords");

        Object prop = propsCls.getConstructor().newInstance();
        setIntField(propsCls, prop, "id", 0);
        setIntField(propsCls, prop, "toolType", TOOL_TYPE_FINGER);

        Object coord = coordsCls.getConstructor().newInstance();
        setFloatField(coordsCls, coord, "x", x);
        setFloatField(coordsCls, coord, "y", y);
        setFloatField(coordsCls, coord, "pressure", Math.max(0.05f, Math.min(1.0f, pressure)));
        setFloatField(coordsCls, coord, "size", Math.max(0.04f, Math.min(0.25f, touchMajor / 520f)));
        setFloatField(coordsCls, coord, "touchMajor", touchMajor);
        setFloatField(coordsCls, coord, "touchMinor", touchMinor);
        setFloatField(coordsCls, coord, "toolMajor", touchMajor);
        setFloatField(coordsCls, coord, "toolMinor", touchMinor);
        setFloatField(coordsCls, coord, "orientation", orientation);

        Object propsArr = Array.newInstance(propsCls, 1);
        Array.set(propsArr, 0, prop);
        Object coordsArr = Array.newInstance(coordsCls, 1);
        Array.set(coordsArr, 0, coord);

        Method obtain = motionEventCls.getMethod(
            "obtain",
            long.class, long.class, int.class, int.class,
            propsArr.getClass(), coordsArr.getClass(),
            int.class, int.class,
            float.class, float.class,
            int.class, int.class, int.class, int.class
        );
        Object event = obtain.invoke(
            null,
            downTime, eventTime, action, 1,
            propsArr, coordsArr,
            0, 0,
            1.0f, 1.0f,
            deviceId, 0, SOURCE_TOUCHSCREEN, 0
        );

        try {
            injectMethod.invoke(inputManager, event, mode);
        } finally {
            try {
                motionEventCls.getMethod("recycle").invoke(event);
            } catch (Throwable ignored) {
            }
        }
    }

    private static void setIntField(Class<?> cls, Object target, String name, int value) throws Exception {
        Field f = cls.getField(name);
        f.setInt(target, value);
    }

    private static void setFloatField(Class<?> cls, Object target, String name, float value) throws Exception {
        Field f = cls.getField(name);
        f.setFloat(target, value);
    }
}
