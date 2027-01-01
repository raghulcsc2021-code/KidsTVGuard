package com.kidstvguard.tv

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.widget.Button
import android.widget.TextView
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import com.kidstvguard.tv.service.AutoCastAccessibilityService
import com.kidstvguard.tv.service.ScreenCastService
import java.net.Inet4Address
import java.net.NetworkInterface
import kotlin.random.Random

class MainActivity : AppCompatActivity() {

    companion object {
        const val PREFS_NAME = "kidstvguard_prefs"
        const val KEY_AUTO_CAST = "auto_cast_enabled"
        const val EXTRA_AUTO_CAST = "extra_auto_cast"
    }

    private lateinit var tvPairingInfo: TextView
    private lateinit var tvPairingCode: TextView
    private lateinit var tvStatus: TextView
    private lateinit var tvTimer: TextView
    private lateinit var tvAiStatus: TextView
    private lateinit var tvParentMessage: TextView

    private var launchedForAutoCast = false

    private val projectionLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        AutoCastAccessibilityService.clearAwaitingPermission()
        if (result.resultCode == Activity.RESULT_OK && result.data != null) {
            val serviceIntent = Intent(this, ScreenCastService::class.java).apply {
                action = ScreenCastService.ACTION_START
                putExtra(ScreenCastService.EXTRA_RESULT_CODE, result.resultCode)
                putExtra(ScreenCastService.EXTRA_RESULT_DATA, result.data)
            }
            ContextCompat.startForegroundService(this, serviceIntent)
            if (launchedForAutoCast) {
                launchedForAutoCast = false
                moveTaskToBack(true)
            }
        } else {
            tvStatus.text = "Screen capture permission denied."
        }
    }

    private val statusReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != ScreenCastService.BROADCAST_STATUS) return
            tvStatus.text = intent.getStringExtra(ScreenCastService.EXTRA_STATUS) ?: ""
            tvTimer.text = intent.getStringExtra(ScreenCastService.EXTRA_TIMER_TEXT) ?: ""
            tvAiStatus.text = intent.getStringExtra(ScreenCastService.EXTRA_AI_TEXT) ?: ""
            val msg = intent.getStringExtra(ScreenCastService.EXTRA_MESSAGE) ?: ""
            if (msg.isNotEmpty()) {
                tvParentMessage.text = "Parent Message: $msg"
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        tvPairingInfo = findViewById(R.id.tvPairingInfo)
        tvPairingCode = findViewById(R.id.tvPairingCode)
        tvStatus = findViewById(R.id.tvStatus)
        tvTimer = findViewById(R.id.tvTimer)
        tvAiStatus = findViewById(R.id.tvAiStatus)
        tvParentMessage = findViewById(R.id.tvParentMessage)

        val ip = getLocalIpAddress() ?: "127.0.0.1"
        val code = Random.nextInt(100000, 999999)
        tvPairingInfo.text = "Stream Endpoint: http://$ip:${ScreenCastService.STREAM_PORT}"
        tvPairingCode.text = "Pairing Code: $code"

        // Always keep the lightweight standby HTTP server listening on port 8080.
        ensureStandbyServer()

        findViewById<Button>(R.id.btnStartCast).setOnClickListener {
            launchedForAutoCast = false
            requestScreenCapture()
        }

        findViewById<Button>(R.id.btnStopCast).setOnClickListener {
            val stopIntent = Intent(this, ScreenCastService::class.java).apply {
                action = ScreenCastService.ACTION_STOP
            }
            startService(stopIntent)
            tvStatus.text = getString(R.string.status_idle)
        }

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val autoCastEnabled = prefs.getBoolean(KEY_AUTO_CAST, true)
        launchedForAutoCast = intent?.getBooleanExtra(EXTRA_AUTO_CAST, false) == true

        if ((launchedForAutoCast || autoCastEnabled) && !ScreenCastService.isProjectionActive) {
            requestScreenCapture()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.getBooleanExtra(EXTRA_AUTO_CAST, false) && !ScreenCastService.isProjectionActive) {
            launchedForAutoCast = true
            ensureStandbyServer()
            requestScreenCapture()
        }
    }

    override fun onStart() {
        super.onStart()
        val filter = IntentFilter(ScreenCastService.BROADCAST_STATUS)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(statusReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(statusReceiver, filter)
        }
    }

    override fun onStop() {
        super.onStop()
        try {
            unregisterReceiver(statusReceiver)
        } catch (_: Exception) {
        }
    }

    private fun ensureStandbyServer() {
        if (!ScreenCastService.isServerRunning) {
            val serverIntent = Intent(this, ScreenCastService::class.java).apply {
                action = ScreenCastService.ACTION_START_SERVER
            }
            ContextCompat.startForegroundService(this, serverIntent)
        }
    }

    private fun requestScreenCapture() {
        // Arm the optional AccessibilityService fallback right before launching the system dialog.
        AutoCastAccessibilityService.markAwaitingPermission()
        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        projectionLauncher.launch(mpm.createScreenCaptureIntent())
    }

    private fun getLocalIpAddress(): String? {
        return try {
            NetworkInterface.getNetworkInterfaces().toList().flatMap { it.inetAddresses.toList() }
                .firstOrNull { !it.isLoopbackAddress && it is Inet4Address }
                ?.hostAddress
        } catch (_: Exception) {
            null
        }
    }
}
