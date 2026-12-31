package com.kidstvguard.flutter.tv_client

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent

class TvRemoteAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: TvRemoteAccessibilityService? = null
            private set

        @Volatile
        var cursorX: Float = 0.5f

        @Volatile
        var cursorY: Float = 0.5f
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var windowManager: WindowManager? = null
    private var cursorView: PointerOverlayView? = null
    private var cursorParams: WindowManager.LayoutParams? = null
    private val hideRunnable = Runnable { cursorView?.visibility = View.GONE }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        mainHandler.post { initCursorOverlay() }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
        removeCursorOverlay()
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    private fun initCursorOverlay() {
        try {
            windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val view = PointerOverlayView(this)
            view.visibility = View.GONE
            val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP_MR1) {
                WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
            } else {
                @Suppress("DEPRECATION")
                WindowManager.LayoutParams.TYPE_SYSTEM_OVERLAY
            }
            val sizePx = (48 * resources.displayMetrics.density).toInt().coerceAtLeast(48)
            val params = WindowManager.LayoutParams(
                sizePx,
                sizePx,
                type,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT
            ).apply {
                gravity = Gravity.TOP or Gravity.START
                x = 0
                y = 0
            }
            windowManager?.addView(view, params)
            cursorView = view
            cursorParams = params
        } catch (_: Exception) {
        }
    }

    private fun removeCursorOverlay() {
        try {
            if (cursorView != null) {
                windowManager?.removeView(cursorView)
            }
        } catch (_: Exception) {
        }
        cursorView = null
        cursorParams = null
    }

    private fun showPointerAt(normX: Float, normY: Float, isClick: Boolean) {
        mainHandler.post {
            val view = cursorView ?: return@post
            val params = cursorParams ?: return@post
            val dm = resources.displayMetrics
            val px = (normX.coerceIn(0.01f, 0.99f) * dm.widthPixels).toInt()
            val py = (normY.coerceIn(0.01f, 0.99f) * dm.heightPixels).toInt()
            val half = params.width / 2
            params.x = px - half
            params.y = py - half
            view.isClickFlash = isClick
            view.visibility = View.VISIBLE
            view.invalidate()
            try {
                windowManager?.updateViewLayout(view, params)
            } catch (_: Exception) {
            }
            if (isClick) {
                mainHandler.postDelayed({
                    view.isClickFlash = false
                    view.invalidate()
                }, 320L)
            }
            mainHandler.removeCallbacks(hideRunnable)
            mainHandler.postDelayed(hideRunnable, 5000L)
        }
    }

    fun performTapNorm(normX: Float, normY: Float): Boolean {
        val dm = resources.displayMetrics
        val nx = normX.coerceIn(0.01f, 0.99f)
        val ny = normY.coerceIn(0.01f, 0.99f)
        cursorX = nx
        cursorY = ny
        showPointerAt(nx, ny, isClick = true)
        return dispatchTapPx(nx * dm.widthPixels, ny * dm.heightPixels)
    }

    fun moveCursor(dxNorm: Float, dyNorm: Float): Pair<Float, Float> {
        cursorX = (cursorX + dxNorm).coerceIn(0.01f, 0.99f)
        cursorY = (cursorY + dyNorm).coerceIn(0.01f, 0.99f)
        showPointerAt(cursorX, cursorY, isClick = false)
        return cursorX to cursorY
    }

    fun clickAtCursor(): Boolean {
        return performTapNorm(cursorX, cursorY)
    }

    fun performSwipeNorm(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long = 220L): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        val dm = resources.displayMetrics
        val startX = x1.coerceIn(0.02f, 0.98f) * dm.widthPixels
        val startY = y1.coerceIn(0.02f, 0.98f) * dm.heightPixels
        val endX = x2.coerceIn(0.02f, 0.98f) * dm.widthPixels
        val endY = y2.coerceIn(0.02f, 0.98f) * dm.heightPixels
        showPointerAt(x2.coerceIn(0.02f, 0.98f), y2.coerceIn(0.02f, 0.98f), isClick = false)

        val path = Path().apply {
            moveTo(startX, startY)
            lineTo(endX, endY)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return dispatchGesture(gesture, null, null)
    }

    fun performRemoteKey(key: String): Boolean {
        val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        return when (key) {
            "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "vol_up" -> {
                am?.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_RAISE, AudioManager.FLAG_SHOW_UI)
                true
            }
            "vol_down" -> {
                am?.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_LOWER, AudioManager.FLAG_SHOW_UI)
                true
            }
            "mute" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    am?.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_TOGGLE_MUTE, AudioManager.FLAG_SHOW_UI)
                }
                true
            }
            "up" -> performSwipeNorm(0.5f, 0.65f, 0.5f, 0.35f, 180L)
            "down" -> performSwipeNorm(0.5f, 0.35f, 0.5f, 0.65f, 180L)
            "left" -> performSwipeNorm(0.65f, 0.5f, 0.35f, 0.5f, 180L)
            "right" -> performSwipeNorm(0.35f, 0.5f, 0.65f, 0.5f, 180L)
            "ok" -> clickAtCursor()
            else -> false
        }
    }

    private fun dispatchTapPx(x: Float, y: Float): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        val path = Path().apply { moveTo(x, y) }
        val stroke = GestureDescription.StrokeDescription(path, 0L, 60L)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return dispatchGesture(gesture, null, null)
    }

    private class PointerOverlayView(context: Context) : View(context) {
        var isClickFlash: Boolean = false

        private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 5f
            color = Color.parseColor("#38BDF8")
        }

        private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = Color.WHITE
        }

        private val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 3f
            color = Color.parseColor("#0284C7")
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val cx = width / 2f
            val cy = height / 2f
            if (isClickFlash) {
                ringPaint.alpha = 220
                canvas.drawCircle(cx, cy, width * 0.42f, ringPaint)
            }
            canvas.drawCircle(cx, cy, width * 0.16f, fillPaint)
            canvas.drawCircle(cx, cy, width * 0.16f, borderPaint)
        }
    }
}
