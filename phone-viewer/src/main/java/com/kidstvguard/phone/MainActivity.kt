package com.kidstvguard.phone

import android.annotation.SuppressLint
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.concurrent.Executors

class MainActivity : AppCompatActivity() {

    private lateinit var etTvUrl: EditText
    private lateinit var webViewStream: WebView
    private lateinit var tvAiScore: TextView
    private lateinit var tvAiSummary: TextView
    private lateinit var tvLog: TextView

    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var polling = false

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        etTvUrl = findViewById(R.id.etTvUrl)
        webViewStream = findViewById(R.id.webViewStream)
        tvAiScore = findViewById(R.id.tvAiScore)
        tvAiSummary = findViewById(R.id.tvAiSummary)
        tvLog = findViewById(R.id.tvLog)

        webViewStream.settings.javaScriptEnabled = true
        webViewStream.settings.loadWithOverviewMode = true
        webViewStream.settings.useWideViewPort = true

        val prefs = getSharedPreferences("kidstvguard_phone", MODE_PRIVATE)
        val savedUrl = prefs.getString("tv_url", null)
        if (!savedUrl.isNullOrBlank()) {
            etTvUrl.setText(savedUrl)
        }

        findViewById<Button>(R.id.btnConnect).setOnClickListener {
            val baseUrl = etTvUrl.text.toString().trim().trimEnd('/')
            if (baseUrl.isNotEmpty()) {
                prefs.edit().putString("tv_url", baseUrl).apply()
                webViewStream.loadUrl("$baseUrl/stream")
                polling = true
                pollStatus(baseUrl)
                tvLog.text = "Connected to $baseUrl/stream"
            }
        }

        findViewById<Button>(R.id.btnDisconnect).setOnClickListener {
            polling = false
            webViewStream.loadUrl("about:blank")
            tvLog.text = "Disconnected."
        }

        findViewById<Button>(R.id.btnTimer15).setOnClickListener {
            sendCommand("action=timer&minutes=15", "15-minute timer sent to TV.")
        }

        findViewById<Button>(R.id.btnTimer30).setOnClickListener {
            sendCommand("action=timer&minutes=30", "30-minute timer sent to TV.")
        }

        findViewById<Button>(R.id.btnStopTv).setOnClickListener {
            sendCommand("action=stop", "Stop / Lock command sent to TV.")
        }

        findViewById<Button>(R.id.btnResumeTv).setOnClickListener {
            sendCommand("action=start", "Start / Unlock command sent to TV.")
        }

        findViewById<Button>(R.id.btnBreakMsg).setOnClickListener {
            val msg = URLEncoder.encode("Eye break time! Please rest your eyes for 5 minutes.", "UTF-8")
            sendCommand("action=message&text=$msg", "Break alert sent to TV.")
        }

        findViewById<Button>(R.id.btnQuota60).setOnClickListener {
            sendCommand("action=quota&minutes=60", "Daily quota set to 60 minutes.")
        }

        findViewById<Button>(R.id.btnQuota120).setOnClickListener {
            sendCommand("action=quota&minutes=120", "Daily quota set to 120 minutes.")
        }

        findViewById<Button>(R.id.btnResetDaily).setOnClickListener {
            sendCommand("action=reset_daily", "Daily watch counter reset & TV unlocked.")
        }

        findViewById<Button>(R.id.btnToggleBedtime).setOnClickListener {
            sendCommand("action=bedtime", "Toggled bedtime lock (9 PM - 6 AM).")
        }
    }

    private fun sendCommand(query: String, successLabel: String) {
        val baseUrl = etTvUrl.text.toString().trim().trimEnd('/')
        executor.execute {
            try {
                val conn = URL("$baseUrl/command?$query").openConnection() as HttpURLConnection
                conn.connectTimeout = 4000
                conn.readTimeout = 4000
                val code = conn.responseCode
                conn.disconnect()
                mainHandler.post {
                    tvLog.text = if (code in 200..299) successLabel else "Command failed (HTTP $code)"
                }
            } catch (e: Exception) {
                mainHandler.post {
                    tvLog.text = "Connection error: ${e.message}"
                }
            }
        }
    }

    private fun pollStatus(baseUrl: String) {
        if (!polling) return
        executor.execute {
            try {
                val conn = URL("$baseUrl/status").openConnection() as HttpURLConnection
                conn.connectTimeout = 3000
                conn.readTimeout = 3000
                val body = conn.inputStream.bufferedReader().readText()
                conn.disconnect()
                val json = JSONObject(body)
                val score = json.optInt("safetyScore", 0)
                val summary = json.optString("summary", "")
                val brightness = json.optInt("brightnessPct", 0)
                val blueLight = json.optInt("blueLightPct", 0)
                val remaining = json.optLong("timerRemainingSec", 0L)
                val locked = json.optBoolean("locked", false)
                val watchedMin = json.optLong("dailyWatchedMin", 0L)
                val limitMin = json.optLong("dailyLimitMin", 120L)
                val bedtimeEnabled = json.optBoolean("bedtimeLockEnabled", true)

                mainHandler.post {
                    tvAiScore.text = "AI Safety Score: $score / 100" + if (locked) " (LOCKED)" else ""
                    val timerPart = if (remaining > 0) " • Timer: ${remaining / 60}m ${remaining % 60}s" else ""
                    val bedtimePart = if (bedtimeEnabled) "ON" else "OFF"
                    tvAiSummary.text = "$summary\nBrightness: $brightness% • Blue-light: $blueLight%$timerPart\nToday: ${watchedMin}m / ${limitMin}m • Bedtime Guard: $bedtimePart"
                }
            } catch (_: Exception) {
            } finally {
                if (polling) {
                    mainHandler.postDelayed({ pollStatus(baseUrl) }, 2500L)
                }
            }
        }
    }

    override fun onDestroy() {
        polling = false
        super.onDestroy()
    }
}
