package com.sza.pqcontrol.data.bridge

import kotlin.math.min
import kotlin.math.pow

/**
 * Bounded exponential backoff for stream reconnects (1s -> 2s -> 4s -> 8s -> 16s -> 30s cap).
 */
class ReconnectBackoffPolicy(
    private val baseDelayMs: Long = 1_000L,
    private val maxDelayMs: Long = 30_000L,
    private val factor: Double = 2.0,
    private val jitterRatio: Double = 0.0,
) {
    init {
        require(baseDelayMs > 0L) { "baseDelayMs must be positive." }
        require(maxDelayMs >= baseDelayMs) { "maxDelayMs must be >= baseDelayMs." }
        require(factor >= 1.0) { "factor must be >= 1.0." }
        require(jitterRatio in 0.0..0.5) { "jitterRatio must be in 0.0..0.5." }
    }

    fun nextDelayMs(attempt: Int, randomSample: Double = 0.5): Long {
        val safeAttempt = attempt.coerceAtLeast(0).coerceAtMost(20)
        val raw = baseDelayMs.toDouble() * factor.pow(safeAttempt.toDouble())
        val capped = min(raw, maxDelayMs.toDouble())
        if (jitterRatio == 0.0) {
            return capped.toLong()
        }
        val centered = (randomSample.coerceIn(0.0, 1.0) - 0.5) * 2.0
        val jittered = capped * (1.0 + centered * jitterRatio)
        return jittered.toLong().coerceIn(baseDelayMs, maxDelayMs)
    }
}
