package com.kidstvguard.flutter.tv_client

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Rect
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

class TvRemoteAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: TvRemoteAccessibilityService? = null
            private set

        @Volatile
        var cursorX: Float = 0.5f

        @Volatile
        var cursorY: Float = 0.5f

        @Volatile
        var autoAcceptProjectionUntilMs: Long = 0L

        @Volatile
        var autoConfirmPowerOffUntilMs: Long = 0L

        @Volatile
        var nightFilterEnabled: Boolean = false
            private set
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var windowManager: WindowManager? = null
    private var cursorView: PointerOverlayView? = null
    private var cursorParams: WindowManager.LayoutParams? = null
    private var nightFilterView: View? = null
    private val hideRunnable = Runnable { cursorView?.visibility = View.GONE }
    private val autoScanRunnable = object : Runnable {
        override fun run() {
            val now = System.currentTimeMillis()
            if (now < autoAcceptProjectionUntilMs) {
                tryAutoAcceptDialogs()
            }
            if (now < autoConfirmPowerOffUntilMs) {
                tryAutoConfirmPowerOff()
            }
            mainHandler.postDelayed(this, 450L)
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        mainHandler.post {
            initCursorOverlay()
            initNightFilterOverlay()
            mainHandler.removeCallbacks(autoScanRunnable)
            mainHandler.postDelayed(autoScanRunnable, 450L)

            val prefs = getSharedPreferences(TvScreenCastService.PREFS_NAME, Context.MODE_PRIVATE)
            val pendingBoot = prefs.getBoolean("pending_boot_autostart", false)
            val wasCasting = prefs.getBoolean("saved_was_casting", false)
            if (pendingBoot || (wasCasting && !TvScreenCastService.isServiceRunning)) {
                prefs.edit().putBoolean("pending_boot_autostart", false).apply()
                autoAcceptProjectionUntilMs = System.currentTimeMillis() + 25_000L
                try {
                    val launchIntent = Intent(this, MainActivity::class.java).apply {
                        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                        putExtra(TvScreenCastService.EXTRA_REQUEST_CAST, true)
                        putExtra(TvScreenCastService.EXTRA_AUTO_MINIMIZE, true)
                    }
                    startActivity(launchIntent)
                } catch (_: Exception) {
                }
            }
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val now = System.currentTimeMillis()
        if (now < autoAcceptProjectionUntilMs) {
            tryAutoAcceptDialogs(event?.source)
        }
        if (now < autoConfirmPowerOffUntilMs) {
            tryAutoConfirmPowerOff(event?.source)
        }
    }

    private fun collectCandidateRoots(eventSource: AccessibilityNodeInfo? = null): List<AccessibilityNodeInfo> {
        val roots = mutableListOf<AccessibilityNodeInfo>()
        try {
            windows?.forEach { w ->
                w.root?.let { roots.add(it) }
            }
        } catch (_: Exception) {
        }
        rootInActiveWindow?.let { r ->
            if (roots.none { it == r }) roots.add(r)
        }
        eventSource?.let { s ->
            if (roots.none { it == s }) roots.add(s)
        }
        return roots
    }

    private fun tryAutoAcceptDialogs(eventSource: AccessibilityNodeInfo? = null) {
        for (root in collectCandidateRoots(eventSource)) {
            val pkg = root.packageName?.toString() ?: ""
            if (pkg.contains("systemui") ||
                pkg.contains("packageinstaller") ||
                pkg.contains("permissioncontroller") ||
                pkg == "android"
            ) {
                val clickedSystem = findAndClickButton(
                    root,
                    listOf(
                        "start now",
                        "while using the app",
                        "only this time",
                        "share screen",
                        "allow",
                        "accept",
                        "cast",
                        "start"
                    )
                )
                if (clickedSystem) {
                    if (pkg.contains("systemui")) {
                        autoAcceptProjectionUntilMs = 0L
                    }
                    return
                }
            } else if (pkg == packageName) {
                if (findAndClickButton(root, listOf("start tv guard"))) {
                    return
                }
            }
        }
    }

    private fun tryAutoConfirmPowerOff(eventSource: AccessibilityNodeInfo? = null) {
        for (root in collectCandidateRoots(eventSource)) {
            if (findAndClickButton(root, listOf("power off", "shut down", "turn off"))) {
                autoConfirmPowerOffUntilMs = 0L
                return
            }
        }
    }

    private fun performClickUpTree(start: AccessibilityNodeInfo): Boolean {
        var current: AccessibilityNodeInfo? = start
        var depth = 0
        while (current != null && depth < 4) {
            if (current.isClickable && current.isEnabled) {
                if (current.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                    return true
                }
            }
            current = current.parent
            depth++
        }
        return false
    }

    private fun findAndClickButton(root: AccessibilityNodeInfo, keywords: List<String>): Boolean {
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        var button1Node: AccessibilityNodeInfo? = null

        while (queue.isNotEmpty()) {
            val node = queue.removeFirst()
            val text = node.text?.toString()?.trim()?.lowercase() ?: ""
            val desc = node.contentDescription?.toString()?.trim()?.lowercase() ?: ""
            val resId = node.viewIdResourceName?.lowercase() ?: ""

            if (keywords.any { kw ->
                    text == kw || desc == kw ||
                        (text.isNotEmpty() && text.contains(kw)) ||
                        (desc.isNotEmpty() && desc.contains(kw))
                }
            ) {
                if (clickOrTapNode(node)) return true
            }
            if (resId == "android:id/button1" || resId.endsWith(":id/button1")) {
                button1Node = node
            }
            for (i in 0 until node.childCount) {
                node.getChild(i)?.let { queue.add(it) }
            }
        }
        if (button1Node != null) {
            return clickOrTapNode(button1Node)
        }
        return false
    }

    private fun clickOrTapNode(node: AccessibilityNodeInfo): Boolean {
        if (performClickUpTree(node)) {
            return true
        }
        val rect = Rect()
        node.getBoundsInScreen(rect)
        if (!rect.isEmpty && rect.width() > 4 && rect.height() > 4) {
            return dispatchTapPx(rect.centerX().toFloat(), rect.centerY().toFloat(), 45L)
        }
        return false
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
        removeOverlays()
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    private fun overlayType(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP_MR1) {
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_SYSTEM_OVERLAY
        }
    }

    private fun initCursorOverlay() {
        try {
            windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val view = PointerOverlayView(this)
            view.visibility = View.GONE
            val sizePx = (56 * resources.displayMetrics.density).toInt().coerceAtLeast(56)
            val params = WindowManager.LayoutParams(
                sizePx,
                sizePx,
                overlayType(),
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

    private fun initNightFilterOverlay() {
        try {
            val view = View(this).apply {
                setBackgroundColor(Color.argb(72, 255, 136, 0))
                visibility = if (nightFilterEnabled) View.VISIBLE else View.GONE
            }
            val params = WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.MATCH_PARENT,
                overlayType(),
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT
            )
            windowManager?.addView(view, params)
            nightFilterView = view
        } catch (_: Exception) {
        }
    }

    fun setNightFilter(enabled: Boolean) {
        nightFilterEnabled = enabled
        mainHandler.post {
            nightFilterView?.visibility = if (enabled) View.VISIBLE else View.GONE
        }
    }

    private fun removeOverlays() {
        try {
            if (cursorView != null) windowManager?.removeView(cursorView)
        } catch (_: Exception) {
        }
        try {
            if (nightFilterView != null) windowManager?.removeView(nightFilterView)
        } catch (_: Exception) {
        }
        cursorView = null
        cursorParams = null
        nightFilterView = null
    }

    private fun showPointerAt(normX: Float, normY: Float, isClick: Boolean) {
        mainHandler.post {
            val view = cursorView ?: return@post
            val params = cursorParams ?: return@post
            val dm = resources.displayMetrics
            val px = (normX.coerceIn(0.01f, 0.99f) * dm.widthPixels).toInt()
            val py = (normY.coerceIn(0.01f, 0.99f) * dm.heightPixels).toInt()
            // Tip of arrow is near (10, 10) inside view
            val tipOffset = (params.width * 0.18f).toInt()
            params.x = px - tipOffset
            params.y = py - tipOffset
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
                }, 260L)
            }
            mainHandler.removeCallbacks(hideRunnable)
            mainHandler.postDelayed(hideRunnable, 12000L)
        }
    }

    fun performTapNorm(normX: Float, normY: Float): Boolean {
        val dm = resources.displayMetrics
        val nx = normX.coerceIn(0.01f, 0.99f)
        val ny = normY.coerceIn(0.01f, 0.99f)
        cursorX = nx
        cursorY = ny
        showPointerAt(nx, ny, isClick = true)
        return dispatchTapPx(nx * dm.widthPixels, ny * dm.heightPixels, 45L)
    }

    fun performLongPressNorm(normX: Float, normY: Float): Boolean {
        val dm = resources.displayMetrics
        val nx = normX.coerceIn(0.01f, 0.99f)
        val ny = normY.coerceIn(0.01f, 0.99f)
        cursorX = nx
        cursorY = ny
        showPointerAt(nx, ny, isClick = true)
        return dispatchTapPx(nx * dm.widthPixels, ny * dm.heightPixels, 650L)
    }

    fun moveCursor(dxNorm: Float, dyNorm: Float): Pair<Float, Float> {
        cursorX = (cursorX + dxNorm).coerceIn(0.01f, 0.99f)
        cursorY = (cursorY + dyNorm).coerceIn(0.01f, 0.99f)
        showPointerAt(cursorX, cursorY, isClick = false)
        return cursorX to cursorY
    }

    fun setCursorNorm(nx: Float, ny: Float): Pair<Float, Float> {
        cursorX = nx.coerceIn(0.01f, 0.99f)
        cursorY = ny.coerceIn(0.01f, 0.99f)
        showPointerAt(cursorX, cursorY, isClick = false)
        return cursorX to cursorY
    }

    fun clickAtCursor(): Boolean {
        return performTapNorm(cursorX, cursorY)
    }

    fun performSwipeNorm(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long = 140L): Boolean {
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

    private fun dispatchMediaKey(keyCode: Int): Boolean {
        val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return false
        am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
        am.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, keyCode))
        return true
    }

    fun performRemoteKey(key: String): Boolean {
        val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        return when (key) {
            "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "notifications" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
            "power_dialog" -> performGlobalAction(GLOBAL_ACTION_POWER_DIALOG)
            "sleep" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
                } else {
                    performGlobalAction(GLOBAL_ACTION_POWER_DIALOG)
                }
            }
            "power_off" -> {
                // 1. Try direct shutdown via su if TV box is rooted
                var shutdownTriggered = false
                try {
                    val p = Runtime.getRuntime().exec(arrayOf("su", "-c", "svc power shutdown || reboot -p"))
                    shutdownTriggered = p.waitFor() == 0
                } catch (_: Exception) {
                }
                if (!shutdownTriggered) {
                    autoConfirmPowerOffUntilMs = System.currentTimeMillis() + 10_000L
                    val dialogOk = performGlobalAction(GLOBAL_ACTION_POWER_DIALOG)
                    if (!dialogOk && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
                    } else {
                        dialogOk
                    }
                } else {
                    true
                }
            }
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
            "play_pause" -> dispatchMediaKey(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            "media_next" -> dispatchMediaKey(KeyEvent.KEYCODE_MEDIA_NEXT)
            "media_prev" -> dispatchMediaKey(KeyEvent.KEYCODE_MEDIA_PREVIOUS)
            "up" -> performSwipeNorm(0.5f, 0.65f, 0.5f, 0.35f, 75L)
            "down" -> performSwipeNorm(0.5f, 0.35f, 0.5f, 0.65f, 75L)
            "left" -> performSwipeNorm(0.65f, 0.5f, 0.35f, 0.5f, 75L)
            "right" -> performSwipeNorm(0.35f, 0.5f, 0.65f, 0.5f, 75L)
            "ok" -> clickAtCursor()
            else -> false
        }
    }

    private fun dispatchTapPx(x: Float, y: Float, durationMs: Long): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        val path = Path().apply { moveTo(x, y) }
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs)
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

        private val glowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 6f
            color = Color.argb(140, 56, 189, 248)
        }

        private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = Color.WHITE
        }

        private val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 2.5f
            color = Color.parseColor("#0284C7")
        }

        private val arrowPath = Path()

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val w = width.toFloat()
            val h = height.toFloat()
            val tipX = w * 0.18f
            val tipY = h * 0.18f

            if (isClickFlash) {
                ringPaint.alpha = 235
                canvas.drawCircle(tipX, tipY, w * 0.30f, ringPaint)
            }

            arrowPath.reset()
            arrowPath.moveTo(tipX, tipY)
            arrowPath.lineTo(tipX, tipY + h * 0.58f)
            arrowPath.lineTo(tipX + w * 0.16f, tipY + h * 0.43f)
            arrowPath.lineTo(tipX + w * 0.30f, tipY + h * 0.65f)
            arrowPath.lineTo(tipX + w * 0.39f, tipY + h * 0.60f)
            arrowPath.lineTo(tipX + w * 0.25f, tipY + h * 0.38f)
            arrowPath.lineTo(tipX + w * 0.45f, tipY + h * 0.36f)
            arrowPath.close()

            canvas.drawPath(arrowPath, glowPaint)
            canvas.drawPath(arrowPath, fillPaint)
            canvas.drawPath(arrowPath, borderPaint)
        }
    }
}
