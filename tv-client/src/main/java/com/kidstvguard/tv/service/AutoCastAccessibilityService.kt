package com.kidstvguard.tv.service

import android.accessibilityservice.AccessibilityService
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Optional fallback for non-rooted Android 10 TV boxes where
 * `appops set com.kidstvguard.tv PROJECT_MEDIA allow` does not suppress
 * the system "Start now?" MediaProjection confirmation dialog.
 *
 * Only clicks when KidsTVGuard explicitly marks that it is awaiting permission
 * within a short timeout window, so unrelated dialogs are never touched.
 */
class AutoCastAccessibilityService : AccessibilityService() {

    companion object {
        private const val PERMISSION_WINDOW_MS = 15_000L

        @Volatile
        private var awaitingUntilMs: Long = 0L

        fun markAwaitingPermission() {
            awaitingUntilMs = System.currentTimeMillis() + PERMISSION_WINDOW_MS
        }

        fun clearAwaitingPermission() {
            awaitingUntilMs = 0L
        }

        fun isAwaitingPermission(): Boolean = System.currentTimeMillis() < awaitingUntilMs
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null || !isAwaitingPermission()) return
        val pkg = event.packageName?.toString() ?: return
        if (pkg != "com.android.systemui") return

        val root = rootInActiveWindow ?: return
        try {
            if (!looksLikeMediaProjectionDialog(root)) return

            val clicked = clickButtonByText(root, "start now") ||
                clickButtonById(root, "android:id/button1")

            if (clicked) {
                clearAwaitingPermission()
            }
        } catch (_: Exception) {
        } finally {
            try {
                root.recycle()
            } catch (_: Exception) {
            }
        }
    }

    override fun onInterrupt() {
        // No-op
    }

    private fun looksLikeMediaProjectionDialog(root: AccessibilityNodeInfo): Boolean {
        val keywords = listOf("recording", "casting", "capture", "kidstvguard")
        val stack = ArrayDeque<AccessibilityNodeInfo>()
        stack.add(root)
        var inspected = 0
        while (stack.isNotEmpty() && inspected < 40) {
            val node = stack.removeFirst()
            inspected++
            val text = node.text?.toString()?.lowercase() ?: ""
            if (text.isNotEmpty() && keywords.any { text.contains(it) }) {
                return true
            }
            for (i in 0 until node.childCount) {
                node.getChild(i)?.let { stack.add(it) }
            }
        }
        return false
    }

    private fun clickButtonByText(root: AccessibilityNodeInfo, labelLower: String): Boolean {
        val matches = root.findAccessibilityNodeInfosByText(labelLower) ?: return false
        for (node in matches) {
            val text = node.text?.toString()?.lowercase()?.trim() ?: ""
            if (text == labelLower && performClickUpTree(node)) {
                return true
            }
        }
        return false
    }

    private fun clickButtonById(root: AccessibilityNodeInfo, viewId: String): Boolean {
        val matches = root.findAccessibilityNodeInfosByViewId(viewId) ?: return false
        for (node in matches) {
            if (performClickUpTree(node)) {
                return true
            }
        }
        return false
    }

    private fun performClickUpTree(start: AccessibilityNodeInfo): Boolean {
        var current: AccessibilityNodeInfo? = start
        var depth = 0
        while (current != null && depth < 4) {
            if (current.isClickable && current.isEnabled) {
                return current.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            }
            current = current.parent
            depth++
        }
        return false
    }
}
