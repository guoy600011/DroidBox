package com.droidbox.home;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;

/**
 * 极轻量硬件 GNSS 唤醒接收器：
 * Android LocationManager 在无任何 App 监听 GNSS 时会丢弃模拟器硬件通道 (emu geo fix) 注入的 NMEA 帧。
 * 当 DroidBox 下发坐标时短暂唤醒 GNSS 硬件会话最多 3.5 秒，收到首个真实无 mock 定位后立即注销，零后台耗电。
 */
public class GnssWakeReceiver extends BroadcastReceiver {

    @Override
    public void onReceive(Context context, Intent intent) {
        final Context appCtx = context.getApplicationContext();
        final LocationManager lm = (LocationManager) appCtx.getSystemService(Context.LOCATION_SERVICE);
        if (lm == null) return;

        final Handler handler = new Handler(Looper.getMainLooper());
        final LocationListener[] holder = new LocationListener[1];
        final Runnable stopTask = new Runnable() {
            @Override
            public void run() {
                if (holder[0] != null) {
                    try {
                        lm.removeUpdates(holder[0]);
                    } catch (Throwable ignored) {
                    }
                    holder[0] = null;
                }
            }
        };

        LocationListener listener = new LocationListener() {
            @Override
            public void onLocationChanged(Location location) {
                handler.removeCallbacks(stopTask);
                handler.postDelayed(stopTask, 400L);
            }

            @Override public void onStatusChanged(String provider, int status, Bundle extras) {}
            @Override public void onProviderEnabled(String provider) {}
            @Override public void onProviderDisabled(String provider) {}
        };
        holder[0] = listener;

        try {
            if (lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 150L, 0f, listener, Looper.getMainLooper());
            }
            if (lm.isProviderEnabled(LocationManager.FUSED_PROVIDER)) {
                lm.requestLocationUpdates(LocationManager.FUSED_PROVIDER, 150L, 0f, listener, Looper.getMainLooper());
            }
            handler.postDelayed(stopTask, 3500L);
        } catch (Throwable ignored) {
            stopTask.run();
        }
    }
}
