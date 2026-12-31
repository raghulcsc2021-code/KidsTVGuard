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
        private const val AUDIO_SAMPLE_RATE = 16000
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
                        if (url.isNotEmpty()) {
                            startAudioStream(url)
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

    private fun startAudioStream(streamUrl: String) {
        stopAudioStream()
        audioPlaying.set(true)

        audioThread = Thread {
            var input: InputStream? = null
            try {
                val minBuf = AudioTrack.getMinBufferSize(
                    AUDIO_SAMPLE_RATE,
                    AudioFormat.CHANNEL_OUT_MONO,
                    AudioFormat.ENCODING_PCM_16BIT
                ).coerceAtLeast(2048)

                val track = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                            .build()
                    )
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(AUDIO_SAMPLE_RATE)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .build()
                    )
                    .setBufferSizeInBytes(minBuf * 2)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()

                audioTrack = track
                track.play()

                val conn = (URL(streamUrl).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 5000
                    readTimeout = 8000
                }
                audioConn = conn
                input = conn.inputStream

                val buf = ByteArray(1024)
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
