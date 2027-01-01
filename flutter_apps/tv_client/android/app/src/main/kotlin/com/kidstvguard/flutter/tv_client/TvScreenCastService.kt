package com.kidstvguard.flutter.tv_client

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.util.Base64
import org.json.JSONObject
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.InputStreamReader
import java.io.OutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder
import java.security.MessageDigest
import java.util.Calendar
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.math.roundToInt

class TvScreenCastService : Service() {

    companion object {
        const val ACTION_START = "com.kidstvguard.flutter.tv_client.ACTION_START"
        const val ACTION_ATTACH_PROJECTION = "com.kidstvguard.flutter.tv_client.ACTION_ATTACH_PROJECTION"
        const val ACTION_STOP = "com.kidstvguard.flutter.tv_client.ACTION_STOP"
        const val ACTION_LOCAL_COMMAND = "com.kidstvguard.flutter.tv_client.ACTION_LOCAL_COMMAND"
        const val ACTION_REFRESH_PORT_FORWARD = "com.kidstvguard.flutter.tv_client.ACTION_REFRESH_PORT_FORWARD"
        const val ACTION_REFRESH_AUDIO = "com.kidstvguard.flutter.tv_client.ACTION_REFRESH_AUDIO"

        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val EXTRA_CMD_ACTION = "cmd_action"
        const val EXTRA_CMD_MINUTES = "cmd_minutes"
        const val EXTRA_CMD_TEXT = "cmd_text"
        const val EXTRA_REQUEST_CAST = "request_cast"

        const val BROADCAST_STATUS = "com.kidstvguard.flutter.tv_client.STATUS_UPDATE"
        const val EXTRA_JSON = "status_json"

        const val STREAM_PORT = 8080
        const val DISCOVERY_PORT = 45678
        const val AUDIO_SAMPLE_RATE = 16000
        private const val NOTIF_ID = 101
        private const val ALERT_NOTIF_ID = 102
        private const val CHANNEL_ID = "kidstvguard_tv_cast"
        private const val ALERT_CHANNEL_ID = "kidstvguard_alerts"

        @Volatile
        var isServiceRunning: Boolean = false
            private set

        @Volatile
        var isLockedNow: Boolean = false
            private set

        @Volatile
        var latestStatusJson: String = "{}"
            private set
    }

    private val running = AtomicBoolean(false)
    private val casting = AtomicBoolean(false)
    private val audioActive = AtomicBoolean(false)
    private val activeViewers = AtomicInteger(0)

    private val latestJpeg = AtomicReference<ByteArray?>(null)
    private val frameSeq = AtomicLong(0L)
    private val frameLock = Object()

    private val audioClientQueues = CopyOnWriteArrayList<LinkedBlockingQueue<ByteArray>>()

    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var audioRecord: AudioRecord? = null
    private var serverSocket: ServerSocket? = null
    private var discoverySocket: DatagramSocket? = null

    private val executor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var captureThread: HandlerThread? = null
    private var captureHandler: Handler? = null

    @Volatile private var timerEndMs: Long = 0L
    @Volatile private var timerTotalSec: Int = 0
    @Volatile private var isLocked: Boolean = false
    @Volatile private var watchedSeconds: Int = 0
    @Volatile private var lastParentMessage: String = "Messages from parent phone will appear here."
    @Volatile private var messageTimestampMs: Long = 0L
    @Volatile private var qualityLevel: String = "medium"
    @Volatile private var bedtimeStartHour: Int = 21
    @Volatile private var bedtimeEndHour: Int = 6
    @Volatile private var dailyLimitMin: Int = 120

    @Volatile private var upnpMapped: Boolean = false
    @Volatile private var publicIp: String = ""
    @Volatile private var portForwardStatus: String = "Checking router UPnP port forwarding..."
    @Volatile private var roomCode: String = ""
    @Volatile private var relayConnected: Boolean = false
    @Volatile private var relayStatus: String = "Starting Cloud Relay..."
    @Volatile private var castError: String = ""
    @Volatile private var audioError: String = ""
    @Volatile private var persistentCast: Boolean = true
    private var mqttRelay: MqttRelayClient? = null
    private var webRtcStreamer: WebRtcStreamer? = null
    @Volatile private var webRtcConnected: Boolean = false
    private var lastRelayFrameMs: Long = 0L
    private var lastRelayStatusMs: Long = 0L

    @Volatile private var safetyScore: Int = 100
    @Volatile private var eyeStrainRisk: String = "LOW"
    @Volatile private var brightnessPct: Int = 55
    @Volatile private var blueLightPct: Int = 34
    @Volatile private var rapidSceneChanges: Int = 0
    private var previousBrightness: Float = 0.5f
    private var lastFrameCaptureMs: Long = 0L
    private var frameCounter: Int = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val prefs = getSharedPreferences("kidstvguard_prefs", Context.MODE_PRIVATE)
        persistentCast = prefs.getBoolean("persistent_cast", true)
        when (intent?.action) {
            ACTION_START, null -> {
                val code = intent?.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
                    ?: Activity.RESULT_CANCELED
                @Suppress("DEPRECATION")
                val data = intent?.getParcelableExtra<Intent>(EXTRA_RESULT_DATA)
                val hasProjection = code == Activity.RESULT_OK && data != null

                startForegroundWithType(hasProjection)

                if (!running.getAndSet(true)) {
                    isServiceRunning = true
                    watchedSeconds = 0
                    rapidSceneChanges = 0
                    isLocked = false
                    isLockedNow = false
                    initAndStartRelay()
                    startHttpServer()
                    startDiscoveryServer()
                    startTickerLoop()
                    refreshPortForwardAsync()
                }
                if (hasProjection && data != null) {
                    startProjection(code, data)
                }
                publishStatus()
            }

            ACTION_ATTACH_PROJECTION -> {
                val code = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
                @Suppress("DEPRECATION")
                val data = intent.getParcelableExtra<Intent>(EXTRA_RESULT_DATA)
                if (code == Activity.RESULT_OK && data != null) {
                    startForegroundWithType(true)
                    startProjection(code, data)
                    publishStatus()
                }
            }

            ACTION_REFRESH_PORT_FORWARD -> {
                refreshPortForwardAsync()
            }

            ACTION_REFRESH_AUDIO -> {
                val proj = mediaProjection
                if (proj != null && !audioActive.get()) {
                    startAudioCapture(proj)
                    publishStatus()
                }
            }

            ACTION_LOCAL_COMMAND -> {
                val cmd = intent.getStringExtra(EXTRA_CMD_ACTION) ?: ""
                val mins = intent.getIntExtra(EXTRA_CMD_MINUTES, 15)
                val text = intent.getStringExtra(EXTRA_CMD_TEXT) ?: ""
                applyCommand(cmd, mins, text, emptyMap())
            }

            ACTION_STOP -> {
                stopEverything()
                return START_NOT_STICKY
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        stopEverything()
        super.onDestroy()
    }

    private fun getLocalIpAddress(): String {
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces()
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (!addr.isLoopbackAddress && addr is Inet4Address) {
                        val host = addr.hostAddress ?: continue
                        if (!host.startsWith("169.254.")) return host
                    }
                }
            }
        } catch (_: Exception) {
        }
        return "0.0.0.0"
    }

    private fun getGlobalIpv6Address(): String {
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces()
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (!addr.isLoopbackAddress && !addr.isLinkLocalAddress && !addr.isSiteLocalAddress &&
                        addr is java.net.Inet6Address
                    ) {
                        val host = addr.hostAddress?.substringBefore("%") ?: continue
                        if (!host.startsWith("fe80", ignoreCase = true) &&
                            !host.startsWith("fc", ignoreCase = true) &&
                            !host.startsWith("fd", ignoreCase = true)
                        ) {
                            return host
                        }
                    }
                }
            }
        } catch (_: Exception) {
        }
        return ""
    }

    private fun initAndStartRelay() {
        val prefs = getSharedPreferences("kidstvguard_prefs", Context.MODE_PRIVATE)
        var code = prefs.getString("room_code", null)
        if (code.isNullOrBlank() || code.length != 6) {
            code = (100000 + kotlin.random.Random.nextInt(899999)).toString()
            prefs.edit().putString("room_code", code).apply()
        }
        roomCode = code
        webRtcStreamer?.dispose()
        webRtcStreamer = WebRtcStreamer(
            context = this,
            sendSignal = { subtopic, json ->
                mqttRelay?.publishWebRtcSignal(subtopic, json)
            },
            onConnectionStateChanged = { ok ->
                webRtcConnected = ok
                publishStatus()
            }
        )
        mqttRelay?.stop()
        mqttRelay = MqttRelayClient(
            roomCode = code,
            onCommand = { query ->
                val params = query.split("&").mapNotNull {
                    val kv = it.split("=", limit = 2)
                    if (kv.size == 2) kv[0] to URLDecoder.decode(kv[1], "UTF-8") else null
                }.toMap()
                val action = params["action"] ?: ""
                val minutes = params["minutes"]?.toIntOrNull() ?: 15
                val text = params["text"]
                mainHandler.post {
                    applyCommand(action, minutes, text, params)
                }
            },
            onStateChanged = { ok, msg ->
                relayConnected = ok
                relayStatus = msg
                publishStatus()
            },
            onWebRtcSignal = { kind, msg ->
                executor.execute {
                    webRtcStreamer?.handleSignal(kind, msg)
                }
            }
        ).also { it.start() }
    }

    private fun showCastPromptNotification() {
        try {
            val manager = getSystemService(NotificationManager::class.java) ?: return
            val launchIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra(EXTRA_REQUEST_CAST, true)
            }
            val pi = PendingIntent.getActivity(
                this,
                2,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, ALERT_CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this).setPriority(Notification.PRIORITY_HIGH)
            }
            val notif = builder
                .setContentTitle("Parent Requested Screen Cast")
                .setContentText("Tap here to start TV screen mirroring")
                .setSmallIcon(android.R.drawable.ic_menu_view)
                .setContentIntent(pi)
                .setAutoCancel(true)
                .build()
            manager.notify(ALERT_NOTIF_ID + 1, notif)
        } catch (_: Exception) {
        }
    }

    private fun refreshPortForwardAsync() {
        executor.execute {
            val localIp = getLocalIpAddress()
            val res = UpnpPortForwarder.setupPortForward(localIp, STREAM_PORT)
            upnpMapped = res.upnpMapped
            publicIp = res.publicIp
            portForwardStatus = res.message
            publishStatus()
        }
    }

    private fun startForegroundWithType(hasProjection: Boolean) {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "KidsTVGuard TV Guard & Cast",
                NotificationManager.IMPORTANCE_LOW
            )
            manager?.createNotificationChannel(channel)

            val alertChannel = NotificationChannel(
                ALERT_CHANNEL_ID,
                "Parent Alerts",
                NotificationManager.IMPORTANCE_HIGH
            )
            manager?.createNotificationChannel(alertChannel)
        }

        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val remaining = remainingSeconds()
        val contentText = when {
            isLocked -> "TV LOCKED • Unlock only from Parent Phone"
            remaining > 0 -> "Timer: ${remaining / 60}m ${remaining % 60}s • Port $STREAM_PORT"
            casting.get() -> "Live Screen & Audio Cast active on port $STREAM_PORT"
            else -> "Background TV Guard ready on port $STREAM_PORT"
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val notification = builder
            .setContentTitle("KidsTVGuard TV Active")
            .setContentText(contentText)
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val fgsType = if (hasProjection || casting.get()) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            } else {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            }
            try {
                startForeground(NOTIF_ID, notification, fgsType)
            } catch (e: Exception) {
                castError = e.message ?: "Foreground type error"
                try {
                    startForeground(NOTIF_ID, notification)
                } catch (_: Exception) {
                }
            }
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }

    private fun showParentAlertNotification(message: String) {
        try {
            val manager = getSystemService(NotificationManager::class.java) ?: return
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, ALERT_CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this).setPriority(Notification.PRIORITY_HIGH)
            }
            val notif = builder
                .setContentTitle("Message from Parent")
                .setContentText(message)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setAutoCancel(true)
                .build()
            manager.notify(ALERT_NOTIF_ID, notif)
        } catch (_: Exception) {
        }
    }

    private fun startProjection(resultCode: Int, data: Intent) {
        stopProjectionOnly()
        try {
            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val projection = mpm.getMediaProjection(resultCode, data) ?: return
            mediaProjection = projection

            projection.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() {
                    casting.set(false)
                    stopProjectionOnly()
                    publishStatus()
                }
            }, mainHandler)

            val (width, height) = when (qualityLevel) {
                "low" -> 640 to 360
                "high" -> 1280 to 720
                else -> 960 to 540
            }
            val dpi = resources.displayMetrics.densityDpi

            captureThread = HandlerThread("TvCastCapture").apply { start() }
            captureHandler = Handler(captureThread!!.looper)

            imageReader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
            virtualDisplay = projection.createVirtualDisplay(
                "KidsTVGuardDisplay",
                width,
                height,
                dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR or DisplayManager.VIRTUAL_DISPLAY_FLAG_PUBLIC,
                imageReader?.surface,
                null,
                captureHandler
            )

            casting.set(true)
            castError = ""
            startAudioCapture(projection)

            imageReader?.setOnImageAvailableListener({ reader ->
                val image = reader.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    val now = System.currentTimeMillis()
                    val minIntervalMs = when (qualityLevel) {
                        "low" -> 80L
                        "high" -> 42L
                        else -> 50L
                    }
                    if (now - lastFrameCaptureMs < minIntervalMs) {
                        return@setOnImageAvailableListener
                    }
                    lastFrameCaptureMs = now

                    val hasViewers = activeViewers.get() > 0 || relayConnected || webRtcConnected
                    frameCounter++
                    if (!hasViewers && frameCounter % 30 != 0) {
                        return@setOnImageAvailableListener
                    }

                    val plane = image.planes[0]
                    val buffer = plane.buffer
                    buffer.rewind()
                    val pixelStride = plane.pixelStride
                    val rowStride = plane.rowStride
                    val rowPadding = rowStride - pixelStride * width

                    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    try {
                        if (rowPadding == 0 && pixelStride == 4 && buffer.remaining() >= width * height * 4) {
                            bitmap.copyPixelsFromBuffer(buffer)
                        } else {
                            val rowBytes = ByteArray(rowStride)
                            val pixelRow = IntArray(width)
                            for (y in 0 until height) {
                                val toRead = minOf(rowStride, buffer.remaining())
                                if (toRead < width * pixelStride) break
                                buffer.get(rowBytes, 0, toRead)
                                for (x in 0 until width) {
                                    val off = x * pixelStride
                                    val r = rowBytes[off].toInt() and 0xFF
                                    val g = rowBytes[off + 1].toInt() and 0xFF
                                    val b = rowBytes[off + 2].toInt() and 0xFF
                                    val a = rowBytes[off + 3].toInt() and 0xFF
                                    pixelRow[x] = (a shl 24) or (r shl 16) or (g shl 8) or b
                                }
                                bitmap.setPixels(pixelRow, 0, width, 0, y, width, 1)
                            }
                        }

                        if (webRtcConnected) {
                            webRtcStreamer?.pushBitmap(bitmap)
                        }

                        if (!webRtcConnected || activeViewers.get() > 0) {
                            val jpegQuality = when (qualityLevel) {
                                "low" -> 42
                                "high" -> 70
                                else -> 55
                            }
                            val out = ByteArrayOutputStream(32 * 1024)
                            bitmap.compress(Bitmap.CompressFormat.JPEG, jpegQuality, out)
                            val jpegBytes = out.toByteArray()
                            latestJpeg.set(jpegBytes)
                            frameSeq.incrementAndGet()
                            synchronized(frameLock) {
                                frameLock.notifyAll()
                            }
                            if (!webRtcConnected && relayConnected && now - lastRelayFrameMs >= 200L) {
                                lastRelayFrameMs = now
                                executor.execute { mqttRelay?.publishFrame(jpegBytes) }
                            }
                        }

                        if (frameCounter % 15 == 0) {
                            analyzeBitmap(bitmap)
                        }
                    } finally {
                        bitmap.recycle()
                    }
                } catch (e: Exception) {
                    castError = e.message ?: "Frame capture error"
                } finally {
                    image.close()
                }
            }, captureHandler)
        } catch (e: Exception) {
            casting.set(false)
            castError = e.message ?: "MediaProjection failed"
        }
    }

    private fun startAudioCapture(projection: MediaProjection) {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            audioActive.set(false)
            audioError = "Needs Audio permission on TV"
            return
        }
        try {
            val audioFormat = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(AUDIO_SAMPLE_RATE)
                .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                .build()

            val minBuf = AudioRecord.getMinBufferSize(
                AUDIO_SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            ).coerceAtLeast(2048)

            var recorder: AudioRecord? = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                try {
                    val config = AudioPlaybackCaptureConfiguration.Builder(projection)
                        .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                        .addMatchingUsage(AudioAttributes.USAGE_GAME)
                        .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                        .build()
                    val playbackRec = AudioRecord.Builder()
                        .setAudioFormat(audioFormat)
                        .setBufferSizeInBytes(minBuf * 4)
                        .setAudioPlaybackCaptureConfig(config)
                        .build()
                    if (playbackRec.state == AudioRecord.STATE_INITIALIZED) {
                        recorder = playbackRec
                    } else {
                        playbackRec.release()
                    }
                } catch (_: Exception) {
                }
            } else {
                val micRec = AudioRecord.Builder()
                    .setAudioSource(android.media.MediaRecorder.AudioSource.DEFAULT)
                    .setAudioFormat(audioFormat)
                    .setBufferSizeInBytes(minBuf * 4)
                    .build()
                if (micRec.state == AudioRecord.STATE_INITIALIZED) {
                    recorder = micRec
                } else {
                    micRec.release()
                }
            }

            if (recorder == null) {
                audioActive.set(false)
                audioError = "Audio capture unavailable on this device"
                return
            }

            audioRecord = recorder
            recorder.startRecording()
            audioActive.set(true)
            audioError = ""

            executor.execute {
                val buf = ByteArray(1280)
                val relayAccumulator = ByteArrayOutputStream(8192)
                while (running.get() && audioActive.get()) {
                    try {
                        val read = recorder.read(buf, 0, buf.size)
                        if (read > 0) {
                            val copy = buf.copyOf(read)
                            for (q in audioClientQueues) {
                                if (!q.offer(copy)) {
                                    q.poll()
                                    q.offer(copy)
                                }
                            }
                            if (relayConnected) {
                                relayAccumulator.write(copy)
                                if (relayAccumulator.size() >= 7680) {
                                    val batch = relayAccumulator.toByteArray()
                                    relayAccumulator.reset()
                                    executor.execute { mqttRelay?.publishAudio(batch) }
                                }
                            } else if (relayAccumulator.size() > 0) {
                                relayAccumulator.reset()
                            }
                        }
                    } catch (_: Exception) {
                        break
                    }
                }
            }
        } catch (e: Exception) {
            audioActive.set(false)
            audioError = e.message ?: "Audio capture error"
        }
    }

    private fun stopProjectionOnly() {
        casting.set(false)
        audioActive.set(false)
        audioClientQueues.clear()
        try {
            audioRecord?.stop()
        } catch (_: Exception) {
        }
        try {
            audioRecord?.release()
        } catch (_: Exception) {
        }
        audioRecord = null
        try {
            virtualDisplay?.release()
        } catch (_: Exception) {
        }
        virtualDisplay = null
        try {
            imageReader?.close()
        } catch (_: Exception) {
        }
        imageReader = null
        try {
            mediaProjection?.stop()
        } catch (_: Exception) {
        }
        mediaProjection = null
        try {
            captureThread?.quitSafely()
        } catch (_: Exception) {
        }
        captureThread = null
        captureHandler = null
    }

    private fun analyzeBitmap(bitmap: Bitmap) {
        val stepX = (bitmap.width / 24).coerceAtLeast(1)
        val stepY = (bitmap.height / 16).coerceAtLeast(1)
        var totalR = 0L
        var totalG = 0L
        var totalB = 0L
        var count = 0L

        var y = 0
        while (y < bitmap.height) {
            var x = 0
            while (x < bitmap.width) {
                val pixel = bitmap.getPixel(x, y)
                totalR += Color.red(pixel)
                totalG += Color.green(pixel)
                totalB += Color.blue(pixel)
                count++
                x += stepX
            }
            y += stepY
        }

        val avgR = if (count > 0) totalR.toFloat() / count else 0f
        val avgG = if (count > 0) totalG.toFloat() / count else 0f
        val avgB = if (count > 0) totalB.toFloat() / count else 0f
        val brightness = (0.299f * avgR + 0.587f * avgG + 0.114f * avgB) / 255f
        val blueRatio = avgB / (avgR + avgG + avgB + 1f)

        if (abs(brightness - previousBrightness) > 0.25f) {
            rapidSceneChanges++
        }
        previousBrightness = brightness
        brightnessPct = (brightness * 100f).roundToInt().coerceIn(0, 100)
        blueLightPct = (blueRatio * 100f).roundToInt().coerceIn(0, 100)
        recomputeAiMetrics()
    }

    private fun isBedtimeNow(): Boolean {
        val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
        return if (bedtimeStartHour > bedtimeEndHour) {
            hour >= bedtimeStartHour || hour < bedtimeEndHour
        } else {
            hour in bedtimeStartHour until bedtimeEndHour
        }
    }

    private fun recomputeAiMetrics() {
        val mins = watchedSeconds / 60
        var strain = 0
        if (brightnessPct > 72) strain += 25
        if (blueLightPct > 38) strain += 30
        strain += (mins / 2).coerceAtMost(45)

        eyeStrainRisk = when {
            strain >= 70 -> "HIGH"
            strain >= 40 -> "MODERATE"
            else -> "LOW"
        }

        val bedtime = isBedtimeNow()
        val penalty = (if (bedtime) 20 else 0) +
            (if (eyeStrainRisk == "HIGH") 20 else if (eyeStrainRisk == "MODERATE") 10 else 0) +
            (if (rapidSceneChanges > 15) 10 else 0) +
            (if (mins >= dailyLimitMin) 15 else 0)
        safetyScore = (100 - penalty).coerceIn(10, 100)
    }

    private fun buildSummary(): String {
        val mins = watchedSeconds / 60
        val parts = mutableListOf(
            "Watched ${mins}m",
            "Eye-strain: $eyeStrainRisk"
        )
        if (isBedtimeNow()) parts.add("Bedtime alert active")
        if (rapidSceneChanges > 15) parts.add("Fast scene changes")
        if (mins >= dailyLimitMin) parts.add("Daily limit reached")
        return parts.joinToString(" • ")
    }

    private fun remainingSeconds(): Int {
        if (timerEndMs <= 0L) return 0
        val diff = timerEndMs - System.currentTimeMillis()
        if (diff <= 0L) return 0
        return ((diff + 999L) / 1000L).toInt()
    }

    private fun startTickerLoop() {
        mainHandler.postDelayed(object : Runnable {
            override fun run() {
                if (!running.get()) return
                if (!isLocked) {
                    watchedSeconds++
                }
                if (timerEndMs > 0L && System.currentTimeMillis() >= timerEndMs) {
                    timerEndMs = 0L
                    isLocked = true
                    isLockedNow = true
                    lastParentMessage = "Time's up! TV is locked until parent unlocks it."
                    bringLockScreenToFront(requestCast = false)
                } else if (isLocked && watchedSeconds % 2 == 0) {
                    // Keep lock screen in front so TV remote cannot escape it
                    bringLockScreenToFront(requestCast = false)
                }
                recomputeAiMetrics()
                publishStatus()
                if (watchedSeconds % 5 == 0 || isLocked) {
                    startForegroundWithType(casting.get())
                }
                mainHandler.postDelayed(this, 1000L)
            }
        }, 1000L)
    }

    private fun bringLockScreenToFront(requestCast: Boolean) {
        try {
            val intent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
                if (requestCast) {
                    putExtra(EXTRA_REQUEST_CAST, true)
                }
            }
            startActivity(intent)
        } catch (_: Exception) {
        }
    }

    private fun startHttpServer() {
        executor.execute {
            try {
                serverSocket = ServerSocket().apply {
                    reuseAddress = true
                    bind(InetSocketAddress(STREAM_PORT))
                }
                while (running.get()) {
                    val socket = serverSocket?.accept() ?: break
                    socket.tcpNoDelay = true
                    executor.execute { handleClient(socket) }
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun startDiscoveryServer() {
        executor.execute {
            try {
                discoverySocket = DatagramSocket(DISCOVERY_PORT).apply {
                    broadcast = true
                }
                val buf = ByteArray(512)
                while (running.get()) {
                    val packet = DatagramPacket(buf, buf.size)
                    discoverySocket?.receive(packet) ?: break
                    val msg = String(packet.data, 0, packet.length, Charsets.UTF_8).trim()
                    if (msg.startsWith("KIDSTVGUARD_DISCOVER")) {
                        val replyJson = JSONObject().apply {
                            put("app", "KidsTVGuard")
                            put("port", STREAM_PORT)
                            put("deviceName", Build.MODEL ?: "Android TV")
                            put("casting", casting.get())
                            put("locked", isLocked)
                            put("roomCode", roomCode)
                        }.toString().toByteArray(Charsets.UTF_8)
                        val reply = DatagramPacket(
                            replyJson,
                            replyJson.size,
                            packet.address,
                            packet.port
                        )
                        discoverySocket?.send(reply)
                    }
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun handleClient(socket: Socket) {
        socket.use { s ->
            s.tcpNoDelay = true
            s.soTimeout = 15000
            val reader = BufferedReader(InputStreamReader(s.getInputStream()))
            val requestLine = reader.readLine() ?: return
            val headers = mutableMapOf<String, String>()
            while (true) {
                val line = reader.readLine() ?: break
                if (line.isEmpty()) break
                val idx = line.indexOf(':')
                if (idx > 0) {
                    headers[line.substring(0, idx).trim().lowercase()] = line.substring(idx + 1).trim()
                }
            }

            val parts = requestLine.split(" ")
            val fullPath = if (parts.size >= 2) parts[1] else "/"
            val path = fullPath.substringBefore("?")
            val out = s.getOutputStream()

            when (path) {
                "/ws_video" -> serveWebSocketVideo(headers, out)
                "/stream" -> serveMjpeg(out)
                "/audio" -> servePcmAudio(out)
                "/frame", "/snapshot.jpg" -> serveSnapshot(out)
                "/status" -> serveStatus(out)
                "/command" -> handleHttpCommand(fullPath, out)
                else -> serveOk(out, "KidsTVGuard Flutter TV Client Running")
            }
        }
    }

    private fun serveWebSocketVideo(headers: Map<String, String>, out: OutputStream) {
        val wsKey = headers["sec-websocket-key"] ?: return
        val acceptBytes = MessageDigest.getInstance("SHA-1")
            .digest((wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toByteArray(Charsets.UTF_8))
        val accept = Base64.encodeToString(acceptBytes, Base64.NO_WRAP)

        val handshake = (
            "HTTP/1.1 101 Switching Protocols\r\n" +
                "Upgrade: websocket\r\n" +
                "Connection: Upgrade\r\n" +
                "Sec-WebSocket-Accept: $accept\r\n\r\n"
            ).toByteArray(Charsets.UTF_8)
        out.write(handshake)
        out.flush()

        var lastSentSeq = -1L
        var lastSentTimeMs = 0L
        while (running.get()) {
            try {
                if (casting.get()) {
                    synchronized(frameLock) {
                        if (frameSeq.get() == lastSentSeq) {
                            frameLock.wait(250L)
                        }
                    }
                    val now = System.currentTimeMillis()
                    val currentSeq = frameSeq.get()
                    val jpeg = latestJpeg.get()
                    if (jpeg != null && (currentSeq != lastSentSeq || now - lastSentTimeMs >= 900L)) {
                        lastSentSeq = currentSeq
                        lastSentTimeMs = now
                        writeWsBinaryFrame(out, jpeg)
                    }
                } else {
                    Thread.sleep(300L)
                }
            } catch (_: Exception) {
                break
            }
        }
    }

    private fun writeWsBinaryFrame(out: OutputStream, payload: ByteArray) {
        val len = payload.size
        if (len < 126) {
            out.write(0x82)
            out.write(len)
        } else if (len < 65536) {
            out.write(0x82)
            out.write(126)
            out.write((len ushr 8) and 0xFF)
            out.write(len and 0xFF)
        } else {
            out.write(0x82)
            out.write(127)
            for (i in 7 downTo 0) {
                out.write(((len.toLong() ushr (i * 8)) and 0xFFL).toInt())
            }
        }
        out.write(payload)
        out.flush()
    }

    private fun servePcmAudio(out: OutputStream) {
        val header = (
            "HTTP/1.1 200 OK\r\n" +
                "Content-Type: application/octet-stream\r\n" +
                "Cache-Control: no-cache, no-store\r\n" +
                "Access-Control-Allow-Origin: *\r\n" +
                "Connection: close\r\n\r\n"
            ).toByteArray()
        out.write(header)
        out.flush()

        val clientQueue = LinkedBlockingQueue<ByteArray>(96)
        audioClientQueues.add(clientQueue)
        var lastWriteMs = System.currentTimeMillis()
        val silenceKeepAlive = ByteArray(320)
        try {
            while (running.get()) {
                val chunk = clientQueue.poll(400L, TimeUnit.MILLISECONDS)
                if (chunk != null) {
                    out.write(chunk)
                    while (true) {
                        val next = clientQueue.poll() ?: break
                        out.write(next)
                    }
                    out.flush()
                    lastWriteMs = System.currentTimeMillis()
                } else if (System.currentTimeMillis() - lastWriteMs >= 1000L) {
                    out.write(silenceKeepAlive)
                    out.flush()
                    lastWriteMs = System.currentTimeMillis()
                }
            }
        } catch (_: Exception) {
        } finally {
            audioClientQueues.remove(clientQueue)
        }
    }

    private fun serveMjpeg(out: OutputStream) {
        val header = (
            "HTTP/1.1 200 OK\r\n" +
                "Cache-Control: no-cache, no-store, must-revalidate\r\n" +
                "Pragma: no-cache\r\n" +
                "Access-Control-Allow-Origin: *\r\n" +
                "Connection: close\r\n" +
                "Content-Type: multipart/x-mixed-replace; boundary=frame\r\n\r\n"
            ).toByteArray()
        out.write(header)
        out.flush()

        var lastSentSeq = -1L
        var lastSentTimeMs = 0L
        activeViewers.incrementAndGet()
        try {
            while (running.get()) {
                try {
                    if (casting.get()) {
                        synchronized(frameLock) {
                            if (frameSeq.get() == lastSentSeq) {
                                frameLock.wait(250L)
                            }
                        }
                        val now = System.currentTimeMillis()
                        val currentSeq = frameSeq.get()
                        val jpeg = latestJpeg.get()
                        if (jpeg != null && (currentSeq != lastSentSeq || now - lastSentTimeMs >= 900L)) {
                            lastSentSeq = currentSeq
                            lastSentTimeMs = now
                            writeMjpegFrame(out, jpeg)
                        }
                    } else {
                        Thread.sleep(300L)
                    }
                } catch (_: Exception) {
                    break
                }
            }
        } finally {
            activeViewers.decrementAndGet().coerceAtLeast(0)
        }
    }

    private fun writeMjpegFrame(out: OutputStream, jpeg: ByteArray) {
        val frameHeader = (
            "--frame\r\n" +
                "Content-Type: image/jpeg\r\n" +
                "Content-Length: ${jpeg.size}\r\n\r\n"
            ).toByteArray()
        out.write(frameHeader)
        out.write(jpeg)
        out.write("\r\n".toByteArray())
        out.flush()
    }

    private fun serveSnapshot(out: OutputStream) {
        val jpeg = latestJpeg.get()
        if (jpeg == null) {
            out.write("HTTP/1.1 204 No Content\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n".toByteArray())
            out.flush()
            return
        }
        val resp = (
            "HTTP/1.1 200 OK\r\n" +
                "Content-Type: image/jpeg\r\n" +
                "Cache-Control: no-cache, no-store, must-revalidate\r\n" +
                "Access-Control-Allow-Origin: *\r\n" +
                "Content-Length: ${jpeg.size}\r\n" +
                "Connection: close\r\n\r\n"
            ).toByteArray()
        out.write(resp)
        out.write(jpeg)
        out.flush()
    }

    private fun buildStatusJson(): String {
        return JSONObject().apply {
            put("streaming", running.get())
            put("casting", casting.get())
            put("audioActive", audioActive.get())
            put("audioSampleRate", AUDIO_SAMPLE_RATE)
            put("remoteControlReady", TvRemoteAccessibilityService.instance != null)
            put("cursorX", TvRemoteAccessibilityService.cursorX.toDouble())
            put("cursorY", TvRemoteAccessibilityService.cursorY.toDouble())
            put("locked", isLocked)
            put("timerRemainingSec", remainingSeconds())
            put("timerTotalSec", timerTotalSec)
            put("watchedSeconds", watchedSeconds)
            put("safetyScore", safetyScore)
            put("eyeStrainRisk", eyeStrainRisk)
            put("bedtimeAlert", isBedtimeNow())
            put("brightnessPct", brightnessPct)
            put("blueLightPct", blueLightPct)
            put("rapidSceneChanges", rapidSceneChanges)
            put("summary", buildSummary())
            put("message", lastParentMessage)
            put("messageTimestampMs", messageTimestampMs)
            put("deviceName", Build.MODEL ?: "Android TV")
            put("quality", qualityLevel)
            put("bedtimeStartHour", bedtimeStartHour)
            put("bedtimeEndHour", bedtimeEndHour)
            put("dailyLimitMin", dailyLimitMin)
            put("localIp", getLocalIpAddress())
            put("ipv6Address", getGlobalIpv6Address())
            put("publicIp", publicIp)
            put("upnpMapped", upnpMapped)
            put("portForwardStatus", portForwardStatus)
            put("roomCode", roomCode)
            put("relayConnected", relayConnected)
            put("webrtcConnected", webRtcConnected)
            put("relayStatus", relayStatus)
            put("castError", castError)
        }.toString()
    }

    private fun serveStatus(out: OutputStream) {
        serveJson(out, buildStatusJson())
    }

    private fun handleHttpCommand(fullPath: String, out: OutputStream) {
        val query = fullPath.substringAfter("?", "")
        val params = query.split("&").mapNotNull {
            val kv = it.split("=", limit = 2)
            if (kv.size == 2) {
                kv[0] to URLDecoder.decode(kv[1], "UTF-8")
            } else null
        }.toMap()

        val action = params["action"] ?: ""
        val minutes = params["minutes"]?.toIntOrNull() ?: 15
        val text = params["text"]

        val ok = applyCommand(action, minutes, text, params)
        serveJson(
            out,
            JSONObject().apply {
                put("ok", ok)
                put("action", action)
                put("timerRemainingSec", remainingSeconds())
                put("locked", isLocked)
                put("cursorX", TvRemoteAccessibilityService.cursorX.toDouble())
                put("cursorY", TvRemoteAccessibilityService.cursorY.toDouble())
            }.toString()
        )
    }

    private fun applyCommand(
        action: String,
        minutes: Int,
        text: String?,
        params: Map<String, String>
    ): Boolean {
        var handled = true
        val remote = TvRemoteAccessibilityService.instance
        when (action) {
            "stop" -> {
                isLocked = true
                isLockedNow = true
                lastParentMessage = "TV locked by parent. Only parent can unlock from phone."
                bringLockScreenToFront(requestCast = false)
            }
            "start" -> {
                isLocked = false
                isLockedNow = false
                lastParentMessage = "TV unlocked by parent."
            }
            "request_cast", "sync_cast" -> {
                if (!casting.get()) {
                    if (persistentCast && remote != null) {
                        TvRemoteAccessibilityService.autoAcceptProjectionUntilMs =
                            System.currentTimeMillis() + 8000L
                    }
                    showCastPromptNotification()
                    bringLockScreenToFront(requestCast = true)
                } else {
                    synchronized(frameLock) {
                        frameLock.notifyAll()
                    }
                }
            }
            "night_filter" -> {
                val enabled = params["enabled"] == "1" || params["enabled"] == "true"
                if (remote != null) {
                    remote.setNightFilter(enabled)
                    handled = true
                } else {
                    handled = false
                }
            }
            "set_persistent_cast" -> {
                val enabled = params["enabled"] != "0" && params["enabled"] != "false"
                persistentCast = enabled
                getSharedPreferences("kidstvguard_prefs", Context.MODE_PRIVATE)
                    .edit()
                    .putBoolean("persistent_cast", enabled)
                    .apply()
            }
            "timer" -> {
                val clamped = minutes.coerceIn(1, 360)
                timerTotalSec = clamped * 60
                timerEndMs = System.currentTimeMillis() + clamped * 60_000L
                isLocked = false
                isLockedNow = false
                lastParentMessage = "Parent set a $clamped-minute TV timer."
            }
            "add_time" -> {
                val addMins = minutes.coerceIn(1, 120)
                val base = if (timerEndMs > System.currentTimeMillis()) timerEndMs else System.currentTimeMillis()
                timerEndMs = base + addMins * 60_000L
                timerTotalSec += addMins * 60
                isLocked = false
                isLockedNow = false
                lastParentMessage = "Parent added +$addMins minutes."
            }
            "cancel_timer" -> {
                timerEndMs = 0L
                timerTotalSec = 0
                lastParentMessage = "TV timer cleared by parent."
            }
            "message" -> {
                val msg = if (!text.isNullOrBlank()) text else "Time for a short break!"
                lastParentMessage = msg
                messageTimestampMs = System.currentTimeMillis()
                showParentAlertNotification(msg)
                bringLockScreenToFront(requestCast = false)
            }
            "quality" -> {
                val quality = params["level"]
                if (quality == "low" || quality == "medium" || quality == "high") {
                    qualityLevel = quality
                }
            }
            "settings" -> {
                val bStart = params["bedtimeStart"]?.toIntOrNull()
                val bEnd = params["bedtimeEnd"]?.toIntOrNull()
                val dLimit = params["dailyLimit"]?.toIntOrNull()
                if (bStart != null && bStart in 0..23) bedtimeStartHour = bStart
                if (bEnd != null && bEnd in 0..23) bedtimeEndHour = bEnd
                if (dLimit != null && dLimit in 15..600) dailyLimitMin = dLimit
                recomputeAiMetrics()
            }
            "touch" -> {
                val x = params["x"]?.toFloatOrNull() ?: 0.5f
                val y = params["y"]?.toFloatOrNull() ?: 0.5f
                handled = remote?.performTapNorm(x, y) ?: false
            }
            "swipe" -> {
                val x1 = params["x1"]?.toFloatOrNull() ?: 0.5f
                val y1 = params["y1"]?.toFloatOrNull() ?: 0.7f
                val x2 = params["x2"]?.toFloatOrNull() ?: 0.5f
                val y2 = params["y2"]?.toFloatOrNull() ?: 0.3f
                handled = remote?.performSwipeNorm(x1, y1, x2, y2) ?: false
            }
            "mouse_move" -> {
                val dx = params["dx"]?.toFloatOrNull() ?: 0f
                val dy = params["dy"]?.toFloatOrNull() ?: 0f
                if (remote != null) {
                    remote.moveCursor(dx, dy)
                    handled = true
                } else {
                    handled = false
                }
            }
            "mouse_click" -> {
                handled = remote?.clickAtCursor() ?: false
            }
            "key" -> {
                val code = params["code"] ?: ""
                handled = remote?.performRemoteKey(code) ?: false
            }
            "refresh_port_forward" -> {
                refreshPortForwardAsync()
            }
            "ping" -> {
            }
            else -> handled = false
        }
        publishStatus()
        startForegroundWithType(casting.get())
        return handled
    }

    private fun publishStatus() {
        val json = buildStatusJson()
        latestStatusJson = json
        val intent = Intent(BROADCAST_STATUS).apply {
            setPackage(packageName)
            putExtra(EXTRA_JSON, json)
        }
        sendBroadcast(intent)
        val now = System.currentTimeMillis()
        if (relayConnected && now - lastRelayStatusMs >= 1800L) {
            lastRelayStatusMs = now
            executor.execute {
                mqttRelay?.publishStatus(json)
            }
        }
    }

    private fun serveJson(out: OutputStream, json: String) {
        val bytes = json.toByteArray(Charsets.UTF_8)
        val resp = (
            "HTTP/1.1 200 OK\r\n" +
                "Content-Type: application/json\r\n" +
                "Access-Control-Allow-Origin: *\r\n" +
                "Cache-Control: no-cache\r\n" +
                "Content-Length: ${bytes.size}\r\n" +
                "Connection: close\r\n\r\n"
            ).toByteArray()
        out.write(resp)
        out.write(bytes)
        out.flush()
    }

    private fun serveOk(out: OutputStream, body: String) {
        val bytes = body.toByteArray(Charsets.UTF_8)
        val resp = (
            "HTTP/1.1 200 OK\r\n" +
                "Content-Type: text/plain\r\n" +
                "Access-Control-Allow-Origin: *\r\n" +
                "Content-Length: ${bytes.size}\r\n" +
                "Connection: close\r\n\r\n"
            ).toByteArray()
        out.write(resp)
        out.write(bytes)
        out.flush()
    }

    private fun stopEverything() {
        running.set(false)
        isServiceRunning = false
        isLockedNow = false
        webRtcStreamer?.dispose()
        webRtcStreamer = null
        webRtcConnected = false
        mqttRelay?.stop()
        mqttRelay = null
        synchronized(frameLock) {
            frameLock.notifyAll()
        }
        audioClientQueues.clear()
        try {
            serverSocket?.close()
        } catch (_: Exception) {
        }
        serverSocket = null
        try {
            discoverySocket?.close()
        } catch (_: Exception) {
        }
        discoverySocket = null
        stopProjectionOnly()
        publishStatus()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }
}
