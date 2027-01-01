package com.kidstvguard.tv.service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat
import com.kidstvguard.tv.MainActivity

/**
 * Starts KidsTVGuard HTTP server service automatically when the Android TV box boots.
 * Screen capture stays idle until a MediaProjection token is acquired (silently via
 * PROJECT_MEDIA AppOp or AutoCastAccessibilityService when MainActivity triggers it).
 */
class BootReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != "android.intent.action.QUICKBOOT_POWERON"
        ) {
            return
        }

        val serverIntent = Intent(context, ScreenCastService::class.java).apply {
            this.action = ScreenCastService.ACTION_START_SERVER
        }
        try {
            ContextCompat.startForegroundService(context, serverIntent)
        } catch (_: Exception) {
        }

        val prefs = context.getSharedPreferences(MainActivity.PREFS_NAME, Context.MODE_PRIVATE)
        val autoCast = prefs.getBoolean(MainActivity.KEY_AUTO_CAST, true)
        if (autoCast) {
            try {
                val launchIntent = Intent(context, MainActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    putExtra(MainActivity.EXTRA_AUTO_CAST, true)
                }
                context.startActivity(launchIntent)
            } catch (_: Exception) {
                // On strict ROMs that block boot activity launch, server is still running on port 8080.
            }
        }
    }
}
