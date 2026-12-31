package com.kidstvguard.flutter.phone_viewer

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "com.kidstvguard.flutter.phone_viewer/native"
        private const val PREFS_NAME = "kidstvguard_parent_prefs"
        private const val DEFAULT_SAMPLE_RATE = 24000
    }

    private val audioPlaying = AtomicBoolean(false)
    private var audioThread: Thread? = null
    private var audioTrack: AudioTrack? = null
    private var audioConn: HttpURLConnection? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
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

                    else -> result.notImplemented()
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

                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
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

    override fun onDestroy() {
        stopAudioStream()
        super.onDestroy()
    }
}
