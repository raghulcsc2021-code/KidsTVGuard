package com.kidstvguard.flutter.tv_client

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_LOCKED_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            action == "android.intent.action.QUICKBOOT_POWERON" ||
            action == "com.htc.intent.action.QUICKBOOT_POWERON"
        ) {
            val prefs = context.getSharedPreferences(TvScreenCastService.PREFS_NAME, Context.MODE_PRIVATE)
            val wasRunning = prefs.getBoolean("saved_was_running", true)
            val wasCasting = prefs.getBoolean("saved_was_casting", true)

            if (!wasRunning) return

            val serviceIntent = Intent(context, TvScreenCastService::class.java).apply {
                this.action = TvScreenCastService.ACTION_START
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(serviceIntent)
            } else {
                context.startService(serviceIntent)
            }

            if (wasCasting) {
                prefs.edit().putBoolean("pending_boot_autostart", true).apply()
                val canLaunchFromBg = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
                    Settings.canDrawOverlays(context) ||
                    TvRemoteAccessibilityService.instance != null
                if (canLaunchFromBg) {
                    prefs.edit().putBoolean("pending_boot_autostart", false).apply()
                    TvRemoteAccessibilityService.autoAcceptProjectionUntilMs =
                        System.currentTimeMillis() + 25_000L
                    try {
                        val activityIntent = Intent(context, MainActivity::class.java).apply {
                            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                            putExtra(TvScreenCastService.EXTRA_REQUEST_CAST, true)
                            putExtra(TvScreenCastService.EXTRA_AUTO_MINIMIZE, true)
                        }
                        context.startActivity(activityIntent)
                    } catch (_: Exception) {
                    }
                }
            }
        }
    }
}
