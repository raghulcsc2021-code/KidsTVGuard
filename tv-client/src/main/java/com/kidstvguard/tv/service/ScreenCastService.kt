package com.kidstvguard.tv.service

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import com.kidstvguard.tv.ai.AiFrameReport
import com.kidstvguard.tv.ai.AiGuardEngine
import org.json.JSONObject
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.InputStreamReader
import java.io.OutputStream
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * Foreground service that runs continuously in standby on the Android TV box:
 *  - Port 8080: MJPEG live stream (/stream) + AI JSON status (/status) + remote control (/command)
 *
 * Frame encoding (JPEG compression) only runs when at least one phone viewer is
 * connected to /stream, keeping the TV box virtually idle when nobody is watching.
 */
class ScreenCastService : Service() {

    companion object {
        const val ACTION_START_SERVER = "com.kidstvguard.tv.ACTION_START_SERVER"
        const val ACTION_START = "com.kidstvguard.tv.ACTION_START"
        const val ACTION_STOP = "com.kidstvguard.tv.ACTION_STOP"
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val STREAM_PORT = 8080

        const val BROADCAST_STATUS = "com.kidstvguard.tv.STATUS_UPDATE"
        const val EXTRA_STATUS = "status"
        const val EXTRA_TIMER_TEXT = "timer_text"
        const val EXTRA_AI_TEXT = "ai_text"
        const val EXTRA_MESSAGE = "message"
        const val EXTRA_LOCKED = "locked"

        @Volatile
        var isProjectionActive: Boolean = false
            private set

        @Volatile
        var isServerRunning: Boolean = false
            private set
    }

    private val running = AtomicBoolean(false)
    private val serverStarted = AtomicBoolean(false)
    private val activeViewers = AtomicInteger(0)
    private val latestJpeg = AtomicReference<ByteArray?>(null)
    private val latestAiReport = AtomicReference(
        AiFrameReport(100, "LOW", false, 50, 33, "AI Guard initialized")
    )

    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var serverSocket: ServerSocket? = null
    private val executor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val aiEngine = AiGuardEngine()

    private var timerEndMs: Long = 0L
    private var isLocked: Boolean = false
    private var lastParentMessage: String = ""
    private var frameCounter: Int = 0
    private var lastViewerEncodeMs: Long = 0L

    private var dailyDateKey: String = ""
    private var dailyWatchedSec: Long = 0L
    private var dailyLimitMin: Long = 120L
    private var bedtimeLockEnabled: Boolean = true
    private var prefsLoaded: Boolean = false

    private val prefs by lazy {
        getSharedPreferences("kidstvguard_prefs", Context.MODE_PRIVATE)
    }

    private fun todayKey(): String {
        val cal = java.util.Calendar.getInstance()
        return "${cal.get(java.util.Calendar.YEAR)}-${cal.get(java.util.Calendar.DAY_OF_YEAR)}"
    }

    private fun isBedtimeHour(): Boolean {
        val hour = java.util.Calendar.getInstance().get(java.util.Calendar.HOUR_OF_DAY)
        return hour >= 21 || hour < 6
    }

    private fun loadDailyPrefsIfNeeded() {
        if (prefsLoaded) return
        prefsLoaded = true
        val today = todayKey()
        val savedDate = prefs.getString("daily_date", today) ?: today
        dailyLimitMin = prefs.getLong("daily_limit_min", 120L)
        bedtimeLockEnabled = prefs.getBoolean("bedtime_lock_enabled", true)
        if (savedDate == today) {
            dailyDateKey = savedDate
            dailyWatchedSec = prefs.getLong("daily_watched_sec", 0L)
        } else {
            dailyDateKey = today
            dailyWatchedSec = 0L
            saveDailyPrefs()
        }
    }

    private fun saveDailyPrefs() {
        prefs.edit()
            .putString("daily_date", dailyDateKey)
            .putLong("daily_watched_sec", dailyWatchedSec)
            .putLong("daily_limit_min", dailyLimitMin)
            .putBoolean("bedtime_lock_enabled", bedtimeLockEnabled)
            .apply()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        loadDailyPrefsIfNeeded()
        when (intent?.action) {
            ACTION_START_SERVER -> {
                ensureServerRunning(withMediaProjection = false)
                broadcastUpdate(
                    if (isProjectionActive) {
                        statusTextForCurrentState()
                    } else {
                        "Standby server active on port $STREAM_PORT (waiting for cast permission)"
                    }
                )
            }
            ACTION_START -> {
                val code = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
                @Suppress("DEPRECATION")
                val data = intent.getParcelableExtra<Intent>(EXTRA_RESULT_DATA)
                val hasToken = code == Activity.RESULT_OK && data != null
                ensureServerRunning(withMediaProjection = hasToken)
                if (hasToken && data != null) {
                    aiEngine.resetSession()
                    startProjection(code, data)
                    broadcastUpdate(statusTextForCurrentState())
                }
            }
            ACTION_STOP -> stopEverything()
        }
        return START_STICKY
    }

    override fun onDestroy() {
        stopEverything()
        super.onDestroy()
    }

    private fun ensureServerRunning(withMediaProjection: Boolean) {
        startForegroundNotification(withMediaProjection)
        if (!running.getAndSet(true)) {
            startTimerLoop()
        }
        if (!serverStarted.getAndSet(true)) {
            isServerRunning = true
            startHttpServer()
        }
    }

    private fun startForegroundNotification(withMediaProjection: Boolean) {
        val channelId = "kidstvguard_cast"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "KidsTVGuard Screen Cast",
                NotificationManager.IMPORTANCE_LOW
            )
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(channel)
        }
        val contentText = if (withMediaProjection || isProjectionActive) {
            "On-demand screen cast active on port $STREAM_PORT"
        } else {
            "Standby server listening on port $STREAM_PORT"
        }
        val notification: Notification = NotificationCompat.Builder(this, channelId)
            .setContentTitle("KidsTVGuard TV Active")
            .setContentText(contentText)
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val fgType = if (withMediaProjection || isProjectionActive) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            } else {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            }
            try {
                startForeground(101, notification, fgType)
            } catch (_: Exception) {
                startForeground(101, notification)
            }
        } else {
            startForeground(101, notification)
        }
    }

    private fun startProjection(resultCode: Int, data: Intent) {
        releaseProjection()

        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val projection = mpm.getMediaProjection(resultCode, data) ?: return
        mediaProjection = projection
        isProjectionActive = true

        projection.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                releaseProjection()
                if (running.get()) {
                    startForegroundNotification(withMediaProjection = false)
                    broadcastUpdate("Cast stopped — standby server active on port $STREAM_PORT")
                }
            }
        }, mainHandler)

        val width = 960
        val height = 540
        val dpi = resources.displayMetrics.densityDpi

        imageReader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
        virtualDisplay = projection.createVirtualDisplay(
            "KidsTVGuardDisplay",
            width,
            height,
            dpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            imageReader?.surface,
            null,
            mainHandler
        )

        imageReader?.setOnImageAvailableListener({ reader ->
            val image = reader.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                frameCounter++
                val hasViewers = activeViewers.get() > 0
                val now = System.currentTimeMillis()
                val shouldRunAi = frameCounter % 30 == 0
                val shouldEncodeForViewer = hasViewers && (now - lastViewerEncodeMs >= 120L)

                // Stay virtually idle when no phone viewer is connected and AI check isn't due.
                if (!shouldEncodeForViewer && !shouldRunAi) {
                    return@setOnImageAvailableListener
                }

                val plane = image.planes[0]
                val buffer = plane.buffer
                val pixelStride = plane.pixelStride
                val rowStride = plane.rowStride
                val rowPadding = rowStride - pixelStride * width
                val bitmap = Bitmap.createBitmap(
                    width + rowPadding / pixelStride,
                    height,
                    Bitmap.Config.ARGB_8888
                )
                bitmap.copyPixelsFromBuffer(buffer)
                val cropped = Bitmap.createBitmap(bitmap, 0, 0, width, height)

                if (shouldEncodeForViewer) {
                    val out = ByteArrayOutputStream()
                    cropped.compress(Bitmap.CompressFormat.JPEG, 60, out)
                    latestJpeg.set(out.toByteArray())
                    lastViewerEncodeMs = now
                }

                if (shouldRunAi) {
                    val report = aiEngine.analyzeFrame(cropped)
                    latestAiReport.set(report)
                    broadcastUpdate(statusTextForCurrentState())
                }

                cropped.recycle()
                bitmap.recycle()
            } catch (_: Exception) {
            } finally {
                image.close()
            }
        }, mainHandler)
    }

    private fun statusTextForCurrentState(): String {
        val viewers = activeViewers.get()
        return when {
            isLocked -> "LOCKED by Parent/Timer"
            !isProjectionActive -> "Standby server active on port $STREAM_PORT"
            viewers > 0 -> "Streaming live to $viewers viewer(s) on port $STREAM_PORT"
            else -> "Ready on port $STREAM_PORT (idle — waiting for phone viewer)"
        }
    }

    private fun startHttpServer() {
        executor.execute {
            try {
                serverSocket = ServerSocket(STREAM_PORT)
                while (running.get()) {
                    val socket = serverSocket?.accept() ?: break
                    executor.execute { handleClient(socket) }
                }
            } catch (_: Exception) {
            } finally {
                serverStarted.set(false)
                isServerRunning = false
            }
        }
    }

    private fun handleClient(socket: Socket) {
        socket.use { s ->
            val reader = BufferedReader(InputStreamReader(s.getInputStream()))
            val requestLine = reader.readLine() ?: return
            val parts = requestLine.split(" ")
            val path = if (parts.size >= 2) parts[1] else "/"
            val out = s.getOutputStream()

            when {
                path.startsWith("/stream") -> serveMjpeg(out)
                path.startsWith("/status") -> serveStatus(out)
                path.startsWith("/command") -> handleCommand(path, out)
                else -> serveOk(out, "KidsTVGuard TV Server Running")
            }
        }
    }

    private fun serveMjpeg(out: OutputStream) {
        val header = (
            "HTTP/1.1 200 OK\r\n" +
                "Cache-Control: no-cache\r\n" +
                "Connection: close\r\n" +
                "Content-Type: multipart/x-mixed-replace; boundary=frame\r\n\r\n"
            ).toByteArray()
        out.write(header)
        out.flush()

        activeViewers.incrementAndGet()
        broadcastUpdate(statusTextForCurrentState())
        try {
            while (running.get()) {
                val jpeg = latestJpeg.get()
                if (jpeg != null) {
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
                Thread.sleep(150)
            }
        } catch (_: Exception) {
            // Viewer disconnected
        } finally {
            activeViewers.decrementAndGet().coerceAtLeast(0)
            if (running.get()) {
                broadcastUpdate(statusTextForCurrentState())
            }
        }
    }

    private fun serveStatus(out: OutputStream) {
        val report = latestAiReport.get()
        val remainingSec = if (timerEndMs > 0L) {
            ((timerEndMs - System.currentTimeMillis()) / 1000L).coerceAtLeast(0L)
        } else 0L
        val json = JSONObject().apply {
            put("streaming", running.get() && isProjectionActive)
            put("serverRunning", isServerRunning)
            put("projectionActive", isProjectionActive)
            put("activeViewers", activeViewers.get())
            put("locked", isLocked)
            put("timerRemainingSec", remainingSec)
            put("safetyScore", report.safetyScore)
            put("eyeStrainRisk", report.eyeStrainRisk)
            put("bedtimeAlert", report.bedtimeAlert)
            put("brightnessPct", report.brightnessPct)
            put("blueLightPct", report.blueLightPct)
            put("summary", report.summary)
            put("message", lastParentMessage)
            put("dailyWatchedMin", dailyWatchedSec / 60L)
            put("dailyWatchedSec", dailyWatchedSec)
            put("dailyLimitMin", dailyLimitMin)
            put("bedtimeLockEnabled", bedtimeLockEnabled)
            put("bedtimeActive", bedtimeLockEnabled && isBedtimeHour())
        }.toString()
        serveJson(out, json)
    }

    private fun handleCommand(path: String, out: OutputStream) {
        val query = path.substringAfter("?", "")
        val params = query.split("&").mapNotNull {
            val kv = it.split("=", limit = 2)
            if (kv.size == 2) kv[0] to java.net.URLDecoder.decode(kv[1], "UTF-8") else null
        }.toMap()

        when (params["action"]) {
            "stop" -> {
                isLocked = true
                lastParentMessage = "TV streaming stopped by parent."
                broadcastUpdate("Stopped by parent phone")
                serveJson(out, """{"ok":true,"action":"stop"}""")
            }
            "start" -> {
                isLocked = false
                lastParentMessage = "TV viewing unlocked by parent."
                broadcastUpdate(statusTextForCurrentState())
                serveJson(out, """{"ok":true,"action":"start"}""")
            }
            "timer" -> {
                val mins = params["minutes"]?.toLongOrNull() ?: 30L
                timerEndMs = System.currentTimeMillis() + mins * 60_000L
                isLocked = false
                lastParentMessage = "Parent set a ${mins}-minute TV timer."
                broadcastUpdate("Timer active: ${mins}m")
                serveJson(out, """{"ok":true,"action":"timer","minutes":$mins}""")
            }
            "message" -> {
                val text = params["text"] ?: "Time for a short break!"
                lastParentMessage = text
                broadcastUpdate("Message received from parent")
                serveJson(out, """{"ok":true,"action":"message"}""")
            }
            "quota" -> {
                val mins = (params["minutes"]?.toLongOrNull() ?: 120L).coerceIn(5L, 720L)
                dailyLimitMin = mins
                saveDailyPrefs()
                lastParentMessage = "Daily TV limit set to ${mins} minutes."
                broadcastUpdate(statusTextForCurrentState())
                serveJson(out, """{"ok":true,"action":"quota","dailyLimitMin":$mins}""")
            }
            "bedtime" -> {
                val enabled = params["enabled"]?.equals("true", ignoreCase = true) ?: !bedtimeLockEnabled
                bedtimeLockEnabled = enabled
                saveDailyPrefs()
                lastParentMessage = if (enabled) "Bedtime lock (9 PM - 6 AM) enabled." else "Bedtime lock disabled."
                broadcastUpdate(statusTextForCurrentState())
                serveJson(out, """{"ok":true,"action":"bedtime","enabled":$enabled}""")
            }
            "reset_daily" -> {
                dailyDateKey = todayKey()
                dailyWatchedSec = 0L
                isLocked = false
                saveDailyPrefs()
                lastParentMessage = "Daily TV watch counter reset by parent."
                broadcastUpdate(statusTextForCurrentState())
                serveJson(out, """{"ok":true,"action":"reset_daily"}""")
            }
            else -> serveJson(out, """{"ok":false,"error":"unknown_action"}""")
        }
    }

    private fun startTimerLoop() {
        mainHandler.postDelayed(object : Runnable {
            override fun run() {
                if (!running.get()) return
                val today = todayKey()
                if (dailyDateKey != today) {
                    dailyDateKey = today
                    dailyWatchedSec = 0L
                    saveDailyPrefs()
                }
                if (isProjectionActive && !isLocked) {
                    dailyWatchedSec++
                    if (dailyWatchedSec % 30L == 0L) {
                        saveDailyPrefs()
                    }
                    if (dailyLimitMin > 0L && dailyWatchedSec >= dailyLimitMin * 60L) {
                        isLocked = true
                        saveDailyPrefs()
                        lastParentMessage = "Daily limit (${dailyLimitMin}m) reached! Time to rest."
                        broadcastUpdate("LOCKED - Daily Quota Reached")
                    } else if (bedtimeLockEnabled && isBedtimeHour()) {
                        isLocked = true
                        lastParentMessage = "Bedtime Guard active (9 PM - 6 AM). Goodnight!"
                        broadcastUpdate("LOCKED - Bedtime Guard")
                    }
                }
                if (timerEndMs > 0L) {
                    val remaining = timerEndMs - System.currentTimeMillis()
                    if (remaining <= 0L) {
                        timerEndMs = 0L
                        isLocked = true
                        lastParentMessage = "Time's up! Please turn off the TV and take a break."
                        broadcastUpdate("LOCKED - Timer Expired")
                    } else {
                        broadcastUpdate(statusTextForCurrentState())
                    }
                }
                mainHandler.postDelayed(this, 1000L)
            }
        }, 1000L)
    }

    private fun broadcastUpdate(statusText: String) {
        val report = latestAiReport.get()
        val remainingSec = if (timerEndMs > 0L) {
            ((timerEndMs - System.currentTimeMillis()) / 1000L).coerceAtLeast(0L)
        } else 0L
        val timerText = if (remainingSec > 0L) {
            "TV Timer: ${remainingSec / 60}m ${remainingSec % 60}s remaining"
        } else if (isLocked) {
            "TV Timer: LOCKED / Time's Up"
        } else {
            "TV Timer: No limit active"
        }

        val intent = Intent(BROADCAST_STATUS).apply {
            setPackage(packageName)
            putExtra(EXTRA_STATUS, statusText)
            putExtra(EXTRA_TIMER_TEXT, timerText)
            putExtra(EXTRA_AI_TEXT, "AI Safety: ${report.safetyScore}/100 | ${report.summary}")
            putExtra(EXTRA_MESSAGE, lastParentMessage)
            putExtra(EXTRA_LOCKED, isLocked)
        }
        sendBroadcast(intent)
    }

    private fun serveJson(out: OutputStream, json: String) {
        val bytes = json.toByteArray()
        val resp = (
            "HTTP/1.1 200 OK\r\n" +
                "Content-Type: application/json\r\n" +
                "Access-Control-Allow-Origin: *\r\n" +
                "Content-Length: ${bytes.size}\r\n" +
                "Connection: close\r\n\r\n"
            ).toByteArray()
        out.write(resp)
        out.write(bytes)
        out.flush()
    }

    private fun serveOk(out: OutputStream, body: String) {
        val bytes = body.toByteArray()
        val resp = (
            "HTTP/1.1 200 OK\r\n" +
                "Content-Type: text/plain\r\n" +
                "Content-Length: ${bytes.size}\r\n" +
                "Connection: close\r\n\r\n"
            ).toByteArray()
        out.write(resp)
        out.write(bytes)
        out.flush()
    }

    private fun releaseProjection() {
        isProjectionActive = false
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
    }

    private fun stopEverything() {
        running.set(false)
        serverStarted.set(false)
        isServerRunning = false
        try {
            serverSocket?.close()
        } catch (_: Exception) {
        }
        releaseProjection()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }
}
