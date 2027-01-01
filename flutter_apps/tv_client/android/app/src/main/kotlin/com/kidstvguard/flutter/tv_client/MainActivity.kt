package com.kidstvguard.flutter.tv_client

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "com.kidstvguard.flutter.tv_client/cast"
        private const val EVENT_CHANNEL = "com.kidstvguard.flutter.tv_client/events"
        private const val REQ_MEDIA_PROJECTION = 4101
        private const val REQ_PERMISSIONS = 4102
    }

    private var pendingStartResult: MethodChannel.Result? = null
    private var isAttachOnly: Boolean = false
    private var pendingProjectionAfterPerm: Boolean = false
    private var projectionPromptInFlight: Boolean = false
    private var projectionPromptStartedAtMs: Long = 0L
    private var eventSink: EventChannel.EventSink? = null
    private var receiverRegistered = false

    private val statusReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val json = intent?.getStringExtra(TvScreenCastService.EXTRA_JSON) ?: return
            eventSink?.success(json)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (TvScreenCastService.isLockedNow) {
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (TvScreenCastService.isLockedNow) {
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (TvScreenCastService.isLockedNow) {
            return true
        }
        return super.onKeyUp(keyCode, event)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent?.getBooleanExtra(TvScreenCastService.EXTRA_REQUEST_CAST, false) == true) {
            isAttachOnly = TvScreenCastService.isServiceRunning
            launchProjectionAfterPermissions()
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startGuard" -> {
                        val requestCast = call.argument<Boolean>("requestCast") ?: true
                        if (requestCast) {
                            if (projectionPromptInFlight &&
                                System.currentTimeMillis() - projectionPromptStartedAtMs < 15_000L
                            ) {
                                result.success(mapOf("started" to TvScreenCastService.isServiceRunning, "casting" to false))
                            } else {
                                pendingStartResult = result
                                isAttachOnly = false
                                launchProjectionAfterPermissions()
                            }
                        } else {
                            requestRequiredPermissionsIfNeeded()
                            startServiceWithoutProjection()
                            result.success(mapOf("started" to true, "casting" to false))
                        }
                    }

                    "enableScreenCast" -> {
                        if (projectionPromptInFlight &&
                            System.currentTimeMillis() - projectionPromptStartedAtMs < 15_000L
                        ) {
                            result.success(mapOf("started" to TvScreenCastService.isServiceRunning, "casting" to false))
                        } else {
                            pendingStartResult = result
                            isAttachOnly = TvScreenCastService.isServiceRunning
                            launchProjectionAfterPermissions()
                        }
                    }

                    "stopGuard" -> {
                        val stopIntent = Intent(this, TvScreenCastService::class.java).apply {
                            action = TvScreenCastService.ACTION_STOP
                        }
                        startService(stopIntent)
                        result.success(true)
                    }

                    "refreshPortForward" -> {
                        val pfIntent = Intent(this, TvScreenCastService::class.java).apply {
                            action = TvScreenCastService.ACTION_REFRESH_PORT_FORWARD
                        }
                        startService(pfIntent)
                        result.success(true)
                    }

                    "requestBatteryUnrestricted" -> {
                        requestBatteryOptimizationExemption()
                        result.success(true)
                    }

                    "openAccessibilitySettings" -> {
                        val opened = openAccessibilitySettingsSafely()
                        result.success(opened)
                    }

                    "minimizeToBackground" -> {
                        moveTaskToBack(true)
                        result.success(true)
                    }

                    "sendLocalCommand" -> {
                        val action = call.argument<String>("action") ?: ""
                        val minutes = call.argument<Int>("minutes") ?: 15
                        val text = call.argument<String>("text") ?: ""
                        val cmdIntent = Intent(this, TvScreenCastService::class.java).apply {
                            this.action = TvScreenCastService.ACTION_LOCAL_COMMAND
                            putExtra(TvScreenCastService.EXTRA_CMD_ACTION, action)
                            putExtra(TvScreenCastService.EXTRA_CMD_MINUTES, minutes)
                            putExtra(TvScreenCastService.EXTRA_CMD_TEXT, text)
                        }
                        startService(cmdIntent)
                        result.success(true)
                    }

                    "requestAudioPermission" -> {
                        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                            val audioIntent = Intent(this, TvScreenCastService::class.java).apply {
                                action = TvScreenCastService.ACTION_REFRESH_AUDIO
                            }
                            startService(audioIntent)
                            result.success(true)
                        } else {
                            pendingProjectionAfterPerm = false
                            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_PERMISSIONS)
                            result.success(false)
                        }
                    }

                    "getStatus" -> {
                        result.success(
                            mapOf(
                                "running" to TvScreenCastService.isServiceRunning,
                                "json" to TvScreenCastService.latestStatusJson,
                                "hasAudioPermission" to (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
                            )
                        )
                    }

                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    registerStatusReceiver()
                    if (TvScreenCastService.isServiceRunning) {
                        events?.success(TvScreenCastService.latestStatusJson)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    unregisterStatusReceiver()
                }
            })
    }

    private fun openAccessibilitySettingsSafely(): Boolean {
        val candidates = listOf(
            Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS),
            Intent().setClassName(
                "com.android.tv.settings",
                "com.android.tv.settings.system.AccessibilityActivity"
            ),
            Intent(Settings.ACTION_SETTINGS),
            Intent().setClassName(
                "com.android.tv.settings",
                "com.android.tv.settings.MainSettings"
            )
        )
        for (candidate in candidates) {
            try {
                if (candidate.resolveActivity(packageManager) != null) {
                    candidate.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(candidate)
                    return true
                }
            } catch (_: Exception) {
            }
        }
        return false
    }

    @SuppressLint("BatteryLife")
    private fun requestBatteryOptimizationExemption() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            if (!pm.isIgnoringBatteryOptimizations(packageName)) {
                try {
                    val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                        data = Uri.parse("package:$packageName")
                    }
                    startActivity(intent)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun requestRequiredPermissionsIfNeeded(): Boolean {
        val needed = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            needed.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            needed.add(Manifest.permission.RECORD_AUDIO)
        }
        if (needed.isNotEmpty()) {
            requestPermissions(needed.toTypedArray(), REQ_PERMISSIONS)
            return true
        }
        return false
    }

    private fun launchProjectionAfterPermissions() {
        projectionPromptInFlight = true
        projectionPromptStartedAtMs = System.currentTimeMillis()
        val prefs = getSharedPreferences("kidstvguard_prefs", Context.MODE_PRIVATE)
        if (prefs.getBoolean("persistent_cast", true) && TvRemoteAccessibilityService.instance != null) {
            TvRemoteAccessibilityService.autoAcceptProjectionUntilMs =
                System.currentTimeMillis() + 20_000L
        }
        val askedAudioOnce = prefs.getBoolean("asked_audio_once", false)
        if (!askedAudioOnce &&
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED
        ) {
            prefs.edit().putBoolean("asked_audio_once", true).apply()
            pendingProjectionAfterPerm = true
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_PERMISSIONS)
            return
        }
        launchMediaProjectionIntentNow()
    }

    private fun launchMediaProjectionIntentNow() {
        try {
            val prefs = getSharedPreferences("kidstvguard_prefs", Context.MODE_PRIVATE)
            if (prefs.getBoolean("persistent_cast", true)) {
                TvRemoteAccessibilityService.autoAcceptProjectionUntilMs =
                    System.currentTimeMillis() + 15_000L
            }
            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            @Suppress("DEPRECATION")
            startActivityForResult(mpm.createScreenCaptureIntent(), REQ_MEDIA_PROJECTION)
        } catch (_: Exception) {
            projectionPromptInFlight = false
            val res = pendingStartResult
            pendingStartResult = null
            if (!isAttachOnly) startServiceWithoutProjection()
            res?.success(mapOf("started" to true, "casting" to false))
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_PERMISSIONS) {
            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED &&
                TvScreenCastService.isServiceRunning
            ) {
                val audioIntent = Intent(this, TvScreenCastService::class.java).apply {
                    action = TvScreenCastService.ACTION_REFRESH_AUDIO
                }
                startService(audioIntent)
            }
            if (pendingProjectionAfterPerm) {
                pendingProjectionAfterPerm = false
                launchMediaProjectionIntentNow()
            }
        }
    }

    private fun startServiceWithoutProjection() {
        val intent = Intent(this, TvScreenCastService::class.java).apply {
            action = TvScreenCastService.ACTION_START
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_MEDIA_PROJECTION) {
            projectionPromptInFlight = false
            TvRemoteAccessibilityService.autoAcceptProjectionUntilMs = 0L
            val res = pendingStartResult
            pendingStartResult = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                val intent = Intent(this, TvScreenCastService::class.java).apply {
                    action = if (isAttachOnly) {
                        TvScreenCastService.ACTION_ATTACH_PROJECTION
                    } else {
                        TvScreenCastService.ACTION_START
                    }
                    putExtra(TvScreenCastService.EXTRA_RESULT_CODE, resultCode)
                    putExtra(TvScreenCastService.EXTRA_RESULT_DATA, data)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    startForegroundService(intent)
                } else {
                    startService(intent)
                }
                res?.success(mapOf("started" to true, "casting" to true))
            } else {
                if (!isAttachOnly) {
                    startServiceWithoutProjection()
                    res?.success(mapOf("started" to true, "casting" to false))
                } else {
                    res?.success(mapOf("started" to TvScreenCastService.isServiceRunning, "casting" to false))
                }
            }
        }
    }

    private fun registerStatusReceiver() {
        if (receiverRegistered) return
        val filter = IntentFilter(TvScreenCastService.BROADCAST_STATUS)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(statusReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(statusReceiver, filter)
        }
        receiverRegistered = true
    }

    private fun unregisterStatusReceiver() {
        if (!receiverRegistered) return
        try {
            unregisterReceiver(statusReceiver)
        } catch (_: Exception) {
        }
        receiverRegistered = false
    }

    override fun onDestroy() {
        unregisterStatusReceiver()
        super.onDestroy()
    }
}
