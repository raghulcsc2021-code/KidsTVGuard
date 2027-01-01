package com.kidstvguard.flutter.tv_client

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.speech.RecognizerIntent
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "com.kidstvguard.flutter.tv_client/cast"
        private const val EVENT_CHANNEL = "com.kidstvguard.flutter.tv_client/events"
        private const val PHONE_CHANNEL = "com.kidstvguard.flutter.phone_viewer/native"
        private const val PREFS_NAME = "kidstvguard_parent_prefs"
        private const val DEFAULT_SAMPLE_RATE = 24000
        private const val TV_ALERT_CHANNEL_ID = "kidstvguard_tv_online"
        private const val REQ_MEDIA_PROJECTION = 4101
        private const val REQ_PERMISSIONS = 4102
        private const val REQ_VOICE = 5201
        private const val REQ_PHONE_PERMS = 5202
    }

    private var pendingStartResult: MethodChannel.Result? = null
    private var isAttachOnly: Boolean = false
    private var pendingProjectionAfterPerm: Boolean = false
    private var projectionPromptInFlight: Boolean = false
    private var projectionPromptStartedAtMs: Long = 0L
    private var shouldAutoMinimizeAfterCast: Boolean = false
    private var eventSink: EventChannel.EventSink? = null
    private var receiverRegistered = false

    private val audioPlaying = AtomicBoolean(false)
    private var audioThread: Thread? = null
    private var audioTrack: AudioTrack? = null
    private var audioConn: HttpURLConnection? = null
    private var pendingVoiceResult: MethodChannel.Result? = null
    private var notifCounter = 200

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
        if (intent?.getBooleanExtra(TvScreenCastService.EXTRA_AUTO_MINIMIZE, false) == true) {
            shouldAutoMinimizeAfterCast = true
        }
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

                    "getStatus" -> {
                        result.success(
                            mapOf(
                                "running" to TvScreenCastService.isServiceRunning,
                                "json" to TvScreenCastService.latestStatusJson,
                                "accessibilityEnabled" to (TvRemoteAccessibilityService.instance != null)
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

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PHONE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startAudio" -> {
                        val url = call.argument<String>("url") ?: ""
                        val sampleRate = call.argument<Int>("sampleRate") ?: DEFAULT_SAMPLE_RATE
                        if (url.isNotEmpty()) {
                            startAudioStream(url, sampleRate)
                        }
                        result.success(true)
                    }

                    "stopAudio" -> {
                        stopAudioStream()
                        result.success(true)
                    }

                    "savePref" -> {
                        val key = call.argument<String>("key") ?: ""
                        val value = call.argument<String>("value") ?: ""
                        if (key.isNotEmpty()) {
                            prefs.edit().putString(key, value).apply()
                        }
                        result.success(true)
                    }

                    "getPref" -> {
                        val key = call.argument<String>("key") ?: ""
                        result.success(prefs.getString(key, "") ?: "")
                    }

                    "requestPhonePermissions" -> {
                        requestPhoneRuntimePermissions()
                        result.success(true)
                    }

                    "notifyTvOnline" -> {
                        val title = call.argument<String>("title") ?: "TV Online"
                        val body = call.argument<String>("body") ?: "Your Android TV is active."
                        postTvAlertNotification(title, body)
                        result.success(true)
                    }

                    "startVoiceCommand" -> {
                        launchVoiceInput(result)
                    }

                    else -> result.notImplemented()
                }
            }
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
        if (TvRemoteAccessibilityService.instance != null) {
            TvRemoteAccessibilityService.autoAcceptProjectionUntilMs =
                System.currentTimeMillis() + 20_000L
        }
        launchMediaProjectionIntentNow()
    }

    private fun launchMediaProjectionIntentNow() {
        try {
            if (TvRemoteAccessibilityService.instance != null) {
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
        if (requestCode == REQ_PERMISSIONS && pendingProjectionAfterPerm) {
            pendingProjectionAfterPerm = false
            launchMediaProjectionIntentNow()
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
                if (shouldAutoMinimizeAfterCast && !TvScreenCastService.isLockedNow) {
                    shouldAutoMinimizeAfterCast = false
                    window?.decorView?.postDelayed({
                        if (!TvScreenCastService.isLockedNow) {
                            moveTaskToBack(true)
                        }
                    }, 350L)
                }
            } else {
                shouldAutoMinimizeAfterCast = false
                if (!isAttachOnly) {
                    startServiceWithoutProjection()
                    res?.success(mapOf("started" to true, "casting" to false))
                } else {
                    res?.success(mapOf("started" to TvScreenCastService.isServiceRunning, "casting" to false))
                }
            }
        } else if (requestCode == REQ_VOICE) {
            val res = pendingVoiceResult
            pendingVoiceResult = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                val matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                res?.success(matches?.firstOrNull() ?: "")
            } else {
                res?.success("")
            }
        }
    }

    private fun startAudioStream(streamUrl: String, sampleRate: Int) {
        stopAudioStream()
        audioPlaying.set(true)

        audioThread = Thread {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO)
            var input: InputStream? = null
            try {
                val minBuf = AudioTrack.getMinBufferSize(
                    sampleRate,
                    AudioFormat.CHANNEL_OUT_MONO,
                    AudioFormat.ENCODING_PCM_16BIT
                ).coerceAtLeast(1024)

                val trackBuilder = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                            .build()
                    )
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(sampleRate)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .build()
                    )
                    .setBufferSizeInBytes(minBuf)
                    .setTransferMode(AudioTrack.MODE_STREAM)

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    trackBuilder.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                }

                val track = trackBuilder.build()
                audioTrack = track
                track.play()

                val conn = (URL(streamUrl).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 4000
                    readTimeout = 8000
                }
                audioConn = conn
                input = conn.inputStream

                val buf = ByteArray(960)
                while (audioPlaying.get()) {
                    val read = input.read(buf)
                    if (read <= 0) break
                    track.write(buf, 0, read)
                }
            } catch (_: Exception) {
            } finally {
                try {
                    input?.close()
                } catch (_: Exception) {
                }
                stopAudioResourcesOnly()
            }
        }.apply {
            isDaemon = true
            start()
        }
    }

    private fun stopAudioStream() {
        audioPlaying.set(false)
        stopAudioResourcesOnly()
        try {
            audioThread?.interrupt()
        } catch (_: Exception) {
        }
        audioThread = null
    }

    private fun stopAudioResourcesOnly() {
        try {
            audioConn?.disconnect()
        } catch (_: Exception) {
        }
        audioConn = null
        try {
            audioTrack?.stop()
        } catch (_: Exception) {
        }
        try {
            audioTrack?.release()
        } catch (_: Exception) {
        }
        audioTrack = null
    }

    private fun requestPhoneRuntimePermissions() {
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
            requestPermissions(needed.toTypedArray(), REQ_PHONE_PERMS)
        }
    }

    private fun postTvAlertNotification(title: String, body: String) {
        try {
            val nm = getSystemService(NotificationManager::class.java) ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    TV_ALERT_CHANNEL_ID,
                    "TV Online Alerts",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "Notifies when the Android TV turns on or comes online"
                }
                nm.createNotificationChannel(channel)
            }
            val openIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pi = PendingIntent.getActivity(
                this,
                1,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, TV_ALERT_CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this).setPriority(Notification.PRIORITY_HIGH)
            }
            val notif = builder
                .setContentTitle(title)
                .setContentText(body)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentIntent(pi)
                .setAutoCancel(true)
                .build()
            nm.notify(notifCounter++, notif)
        } catch (_: Exception) {
        }
    }

    private fun launchVoiceInput(result: MethodChannel.Result) {
        if (pendingVoiceResult != null) {
            result.success("")
            return
        }
        try {
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(
                    RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                    RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
                )
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault())
                putExtra(RecognizerIntent.EXTRA_PROMPT, "Speak a TV command or ask Gemini AI...")
            }
            pendingVoiceResult = result
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_VOICE)
        } catch (_: Exception) {
            pendingVoiceResult = null
            result.success("")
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
        stopAudioStream()
        unregisterStatusReceiver()
        super.onDestroy()
    }
}
