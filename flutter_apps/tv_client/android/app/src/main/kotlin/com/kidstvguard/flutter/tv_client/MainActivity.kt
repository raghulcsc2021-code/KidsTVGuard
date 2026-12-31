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
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "com.kidstvguard.flutter.tv_client/cast"
        private const val EVENT_CHANNEL = "com.kidstvguard.flutter.tv_client/events"
        private const val REQ_MEDIA_PROJECTION = 4101
        private const val REQ_NOTIF_PERMISSION = 4102
    }

    private var pendingStartResult: MethodChannel.Result? = null
    private var pendingPairingCode: String = "000000"
    private var isAttachOnly: Boolean = false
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

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent?.getBooleanExtra(TvScreenCastService.EXTRA_REQUEST_CAST, false) == true) {
            isAttachOnly = TvScreenCastService.isServiceRunning
            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            @Suppress("DEPRECATION")
            startActivityForResult(mpm.createScreenCaptureIntent(), REQ_MEDIA_PROJECTION)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startGuard" -> {
                        val pairingCode = call.argument<String>("pairingCode") ?: "000000"
                        val requestCast = call.argument<Boolean>("requestCast") ?: true
                        requestNotificationPermissionIfNeeded()

                        if (requestCast) {
                            pendingStartResult = result
                            pendingPairingCode = pairingCode
                            isAttachOnly = false
                            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                            @Suppress("DEPRECATION")
                            startActivityForResult(mpm.createScreenCaptureIntent(), REQ_MEDIA_PROJECTION)
                        } else {
                            startServiceWithoutProjection(pairingCode)
                            result.success(mapOf("started" to true, "casting" to false))
                        }
                    }

                    "enableScreenCast" -> {
                        pendingStartResult = result
                        isAttachOnly = TvScreenCastService.isServiceRunning
                        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                        @Suppress("DEPRECATION")
                        startActivityForResult(mpm.createScreenCaptureIntent(), REQ_MEDIA_PROJECTION)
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

                    "getStatus" -> {
                        result.success(
                            mapOf(
                                "running" to TvScreenCastService.isServiceRunning,
                                "json" to TvScreenCastService.latestStatusJson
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

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIF_PERMISSION)
            }
        }
    }

    private fun startServiceWithoutProjection(pairingCode: String) {
        val intent = Intent(this, TvScreenCastService::class.java).apply {
            action = TvScreenCastService.ACTION_START
            putExtra(TvScreenCastService.EXTRA_PAIRING_CODE, pairingCode)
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
                    putExtra(TvScreenCastService.EXTRA_PAIRING_CODE, pendingPairingCode)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    startForegroundService(intent)
                } else {
                    startService(intent)
                }
                res?.success(mapOf("started" to true, "casting" to true))
            } else {
                if (!isAttachOnly) {
                    startServiceWithoutProjection(pendingPairingCode)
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
