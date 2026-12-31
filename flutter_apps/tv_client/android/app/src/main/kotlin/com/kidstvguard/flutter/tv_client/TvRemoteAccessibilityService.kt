package com.kidstvguard.flutter.tv_client

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Path
import android.media.AudioManager
import android.os.Build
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

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    override fun onDestroy() {
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    fun performTapNorm(normX: Float, normY: Float): Boolean {
        val dm = resources.displayMetrics
        val x = (normX.coerceIn(0.01f, 0.99f) * dm.widthPixels)
        val y = (normY.coerceIn(0.01f, 0.99f) * dm.heightPixels)
        cursorX = normX.coerceIn(0.01f, 0.99f)
        cursorY = normY.coerceIn(0.01f, 0.99f)
        return dispatchTapPx(x, y)
    }

    fun moveCursor(dxNorm: Float, dyNorm: Float): Pair<Float, Float> {
        cursorX = (cursorX + dxNorm).coerceIn(0.01f, 0.99f)
        cursorY = (cursorY + dyNorm).coerceIn(0.01f, 0.99f)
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
}
