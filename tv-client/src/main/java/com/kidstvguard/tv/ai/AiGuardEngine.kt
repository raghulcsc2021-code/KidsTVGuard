package com.kidstvguard.tv.ai

import android.graphics.Bitmap
import android.graphics.Color
import java.util.Calendar
import kotlin.math.roundToInt

/**
 * On-device AI Guard engine that analyzes captured TV frames and viewing habits
 * without sending private video frames to external cloud servers.
 */
data class AiFrameReport(
    val safetyScore: Int,
    val eyeStrainRisk: String,
    val bedtimeAlert: Boolean,
    val brightnessPct: Int,
    val blueLightPct: Int,
    val summary: String
)

class AiGuardEngine {

    private var sessionStartMs: Long = System.currentTimeMillis()
    private var previousBrightness: Float = 0f
    private var rapidSceneChanges: Int = 0

    fun resetSession() {
        sessionStartMs = System.currentTimeMillis()
        rapidSceneChanges = 0
    }

    fun analyzeFrame(bitmap: Bitmap): AiFrameReport {
        val sampleStepX = (bitmap.width / 24).coerceAtLeast(1)
        val sampleStepY = (bitmap.height / 16).coerceAtLeast(1)

        var totalR = 0L
        var totalG = 0L
        var totalB = 0L
        var count = 0L

        var y = 0
        while (y < bitmap.height) {
            var x = 0
            while (x < bitmap.width) {
                val pixel = bitmap.getPixel(x, y)
                totalR += Color.red(pixel)
                totalG += Color.green(pixel)
                totalB += Color.blue(pixel)
                count++
                x += sampleStepX
            }
            y += sampleStepY
        }

        val avgR = if (count > 0) totalR.toFloat() / count else 0f
        val avgG = if (count > 0) totalG.toFloat() / count else 0f
        val avgB = if (count > 0) totalB.toFloat() / count else 0f
        val brightness = (0.299f * avgR + 0.587f * avgG + 0.114f * avgB) / 255f
        val blueRatio = avgB / (avgR + avgG + avgB + 1f)

        if (kotlin.math.abs(brightness - previousBrightness) > 0.25f) {
            rapidSceneChanges++
        }
        previousBrightness = brightness

        val minutesWatched = ((System.currentTimeMillis() - sessionStartMs) / 60000L).toInt()
        val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
        val bedtimeAlert = hour >= 21 || hour < 6

        val eyeStrainScore = buildEyeStrainScore(brightness, blueRatio, minutesWatched)
        val eyeStrainRisk = when {
            eyeStrainScore >= 70 -> "HIGH"
            eyeStrainScore >= 40 -> "MODERATE"
            else -> "LOW"
        }

        val safetyPenalty = (if (bedtimeAlert) 20 else 0) +
            (if (eyeStrainRisk == "HIGH") 20 else if (eyeStrainRisk == "MODERATE") 10 else 0) +
            (if (rapidSceneChanges > 15) 10 else 0)
        val safetyScore = (100 - safetyPenalty).coerceIn(10, 100)

        val summary = buildString {
            append("Watched ${minutesWatched}m • Eye-strain: $eyeStrainRisk")
            if (bedtimeAlert) append(" • Bedtime alert active")
            if (rapidSceneChanges > 15) append(" • Fast scene changes detected")
        }

        return AiFrameReport(
            safetyScore = safetyScore,
            eyeStrainRisk = eyeStrainRisk,
            bedtimeAlert = bedtimeAlert,
            brightnessPct = (brightness * 100).roundToInt(),
            blueLightPct = (blueRatio * 100).roundToInt(),
            summary = summary
        )
    }

    private fun buildEyeStrainScore(brightness: Float, blueRatio: Float, minutesWatched: Int): Int {
        var score = 0
        if (brightness > 0.72f) score += 25
        if (blueRatio > 0.38f) score += 30
        score += (minutesWatched / 2).coerceAtMost(45)
        return score.coerceIn(0, 100)
    }
}
