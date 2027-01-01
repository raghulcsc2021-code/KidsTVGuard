package com.kidstvguard.flutter.phone_viewer

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import android.speech.RecognizerIntent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "com.kidstvguard.flutter.phone_viewer/native"
        private const val PREFS_NAME = "kidstvguard_parent_prefs"
        private const val DEFAULT_SAMPLE_RATE = 24000
        private const val TV_ALERT_CHANNEL_ID = "kidstvguard_tv_online"
        private const val REQ_VOICE = 5201
        private const val REQ_PHONE_PERMS = 5202
    }

    private val audioPlaying = AtomicBoolean(false)
    @Volatile
    private var audioGain: Float = 1.2f
    private var audioThread: Thread? = null
    private var audioTrack: AudioTrack? = null
    private var audioConn: HttpURLConnection? = null
    private var pendingVoiceResult: MethodChannel.Result? = null
    private var notifCounter = 200

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startAudio" -> {
                        val url = call.argument<String>("url") ?: ""
                        val sampleRate = call.argument<Int>("sampleRate") ?: DEFAULT_SAMPLE_RATE
                        val gain = call.argument<Double>("gain")?.toFloat()
                        if (gain != null) {
                            audioGain = gain.coerceIn(0.5f, 3.0f)
                        }
                        if (url.isNotEmpty()) {
                            startAudioStream(url, sampleRate)
                        }
                        result.success(true)
                    }

                    "setAudioGain" -> {
                        val gain = call.argument<Double>("gain")?.toFloat() ?: 1.2f
                        audioGain = gain.coerceIn(0.5f, 3.0f)
                        result.success(true)
                    }

                    "isAudioPlaying" -> {
                        result.success(audioPlaying.get())
                    }

                    "stopAudio" -> {
                        stopAudioStream()
                        result.success(true)
                    }

                    "startPcmFeed" -> {
                        val sampleRate = call.argument<Int>("sampleRate") ?: 16000
                        val gain = call.argument<Double>("gain")?.toFloat()
                        if (gain != null) {
                            audioGain = gain.coerceIn(0.5f, 3.0f)
                        }
                        initDirectPcmTrack(sampleRate)
                        result.success(true)
                    }

                    "writePcmFeed" -> {
                        val pcm = call.argument<ByteArray>("pcm")
                        if (pcm != null && pcm.isNotEmpty()) {
                            writeDirectPcm(pcm)
                        }
                        result.success(true)
                    }

                    "stopPcmFeed" -> {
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
                        requestRuntimePermissions()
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

    private fun startAudioStream(streamUrl: String, sampleRate: Int) {
        stopAudioStream()
        audioPlaying.set(true)

        audioThread = Thread {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO)
            while (audioPlaying.get()) {
                var input: InputStream? = null
                try {
                    val minBuf = AudioTrack.getMinBufferSize(
                        sampleRate,
                        AudioFormat.CHANNEL_OUT_MONO,
                        AudioFormat.ENCODING_PCM_16BIT
                    ).coerceAtLeast(2048)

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
                        .setBufferSizeInBytes(minBuf * 4)
                        .setTransferMode(AudioTrack.MODE_STREAM)

                    if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                        trackBuilder.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                    }

                    val track = trackBuilder.build()
                    audioTrack = track
                    track.play()

                    val conn = (URL(streamUrl).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 5000
                        readTimeout = 20000
                    }
                    audioConn = conn
                    input = conn.inputStream

                    val buf = ByteArray(1280)
                    while (audioPlaying.get()) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        val g = audioGain
                        if (g != 1.0f && read >= 2) {
                            var i = 0
                            while (i + 1 < read) {
                                val lo = buf[i].toInt() and 0xFF
                                val hi = buf[i + 1].toInt()
                                val sample = ((hi shl 8) or lo).toShort().toInt()
                                val boosted = (sample * g).toInt().coerceIn(-32768, 32767)
                                buf[i] = (boosted and 0xFF).toByte()
                                buf[i + 1] = ((boosted shr 8) and 0xFF).toByte()
                                i += 2
                            }
                        }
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
                if (audioPlaying.get()) {
                    try {
                        Thread.sleep(1200L)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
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

    private fun initDirectPcmTrack(sampleRate: Int) {
        stopAudioStream()
        try {
            val minBuf = AudioTrack.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            ).coerceAtLeast(2048)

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
                .setBufferSizeInBytes(minBuf * 4)
                .setTransferMode(AudioTrack.MODE_STREAM)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                trackBuilder.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            }

            val track = trackBuilder.build()
            audioTrack = track
            track.play()
            audioPlaying.set(true)
        } catch (_: Exception) {
            audioPlaying.set(false)
        }
    }

    private fun writeDirectPcm(pcm: ByteArray) {
        val track = audioTrack ?: return
        if (!audioPlaying.get()) return
        try {
            val copy = pcm.copyOf()
            val g = audioGain
            if (g != 1.0f && copy.size >= 2) {
                var i = 0
                while (i + 1 < copy.size) {
                    val lo = copy[i].toInt() and 0xFF
                    val hi = copy[i + 1].toInt()
                    val sample = ((hi shl 8) or lo).toShort().toInt()
                    val boosted = (sample * g).toInt().coerceIn(-32768, 32767)
                    copy[i] = (boosted and 0xFF).toByte()
                    copy[i + 1] = ((boosted shr 8) and 0xFF).toByte()
                    i += 2
                }
            }
            track.write(copy, 0, copy.size)
        } catch (_: Exception) {
        }
    }

    private fun requestRuntimePermissions() {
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

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_VOICE) {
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

    override fun onDestroy() {
        stopAudioStream()
        super.onDestroy()
    }
}
