package com.kidstvguard.tv.service

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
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
import java.util.concurrent.atomic.AtomicReference

/**
 * Foreground service that captures the Android TV screen via MediaProjection,
 * runs on-device AI analysis, and exposes:
 *  - Port 8080: MJPEG live stream (/stream) + AI JSON status (/status) + remote control (/command)
 */
class ScreenCastService : Service() {

    companion object {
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
    }

    private val running = AtomicBoolean(false)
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

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                if (!running.getAndSet(true)) {
                    startForegroundNotification()
                    aiEngine.resetSession()
                    val code = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
                    @Suppress("DEPRECATION")
                    val data = intent.getParcelableExtra<Intent>(EXTRA_RESULT_DATA)
                    if (code == Activity.RESULT_OK && data != null) {
                        startProjection(code, data)
                    }
                    startHttpServer()
                    startTimerLoop()
                    broadcastUpdate("Streaming active on port $STREAM_PORT")
                }
            }
            ACTION_STOP -> stopEverything()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopEverything()
        super.onDestroy()
    }

    private fun startForegroundNotification() {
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
        val notification: Notification = NotificationCompat.Builder(this, channelId)
            .setContentTitle("KidsTVGuard TV Active")
            .setContentText("Screen guard & AI safety monitor running on port $STREAM_PORT")
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setOngoing(true)
            .build()
        startForeground(101, notification)
    }

    private fun startProjection(resultCode: Int, data: Intent) {
        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        mediaProjection = mpm.getMediaProjection(resultCode, data)

        val width = 960
        val height = 540
        val dpi = resources.displayMetrics.densityDpi

        imageReader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
        virtualDisplay = mediaProjection?.createVirtualDisplay(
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

                val out = ByteArrayOutputStream()
                cropped.compress(Bitmap.CompressFormat.JPEG, 60, out)
                latestJpeg.set(out.toByteArray())

                frameCounter++
                if (frameCounter % 15 == 0) {
                    val report = aiEngine.analyzeFrame(cropped)
                    latestAiReport.set(report)
                    broadcastUpdate(
                        if (isLocked) "LOCKED by Parent/Timer" else "Streaming active on port $STREAM_PORT"
                    )
                }

                cropped.recycle()
                bitmap.recycle()
            } catch (_: Exception) {
            } finally {
                image.close()
            }
        }, mainHandler)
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
    }

    private fun serveStatus(out: OutputStream) {
        val report = latestAiReport.get()
        val remainingSec = if (timerEndMs > 0L) {
            ((timerEndMs - System.currentTimeMillis()) / 1000L).coerceAtLeast(0L)
        } else 0L
        val json = JSONObject().apply {
            put("streaming", running.get())
            put("locked", isLocked)
            put("timerRemainingSec", remainingSec)
            put("safetyScore", report.safetyScore)
            put("eyeStrainRisk", report.eyeStrainRisk)
            put("bedtimeAlert", report.bedtimeAlert)
            put("brightnessPct", report.brightnessPct)
            put("blueLightPct", report.blueLightPct)
            put("summary", report.summary)
            put("message", lastParentMessage)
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
                broadcastUpdate("Streaming active on port $STREAM_PORT")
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
            else -> serveJson(out, """{"ok":false,"error":"unknown_action"}""")
        }
    }

    private fun startTimerLoop() {
        mainHandler.postDelayed(object : Runnable {
            override fun run() {
                if (!running.get()) return
                if (timerEndMs > 0L) {
                    val remaining = timerEndMs - System.currentTimeMillis()
                    if (remaining <= 0L) {
                        timerEndMs = 0L
                        isLocked = true
                        lastParentMessage = "Time's up! Please turn off the TV and take a break."
                        broadcastUpdate("LOCKED - Timer Expired")
                    } else {
                        broadcastUpdate("Streaming active on port $STREAM_PORT")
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

    private fun stopEverything() {
        running.set(false)
        try {
            serverSocket?.close()
        } catch (_: Exception) {
        }
        virtualDisplay?.release()
        imageReader?.close()
        mediaProjection?.stop()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }
}
