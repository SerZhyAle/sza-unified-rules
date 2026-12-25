package com.sza.pqcontrol.domain.notifications

import java.time.Instant
import java.time.ZoneId
import java.util.Locale

object QuietHoursEvaluator {
    fun isQuietAt(config: QuietHoursConfig, minuteOfDay: Int): Boolean {
        if (!config.enabled) return false
        val start = config.startMinuteOfDay
        val end = config.endMinuteOfDay
        if (start == end) return false
        val normalized = ((minuteOfDay % 1440) + 1440) % 1440
        return if (start < end) {
            normalized in start until end
        } else {
            // Midnight wrap-around window, for example 22:00 - 08:00.
            normalized >= start || normalized < end
        }
    }

    fun isQuietAtEpochMs(
        config: QuietHoursConfig,
        epochMs: Long,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): Boolean {
        if (!config.enabled) return false
        val localTime = Instant.ofEpochMilli(epochMs).atZone(zoneId).toLocalTime()
        val minuteOfDay = (localTime.hour * 60) + localTime.minute
        return isQuietAt(config, minuteOfDay)
    }

    fun isMidnightWrapAround(config: QuietHoursConfig): Boolean =
        config.startMinuteOfDay > config.endMinuteOfDay

    fun formatMinuteOfDay(minuteOfDay: Int): String {
        val clamped = ((minuteOfDay % 1440) + 1440) % 1440
        val hour = clamped / 60
        val minute = clamped % 60
        return String.format(Locale.US, "%02d:%02d", hour, minute)
    }

    fun formatWindow(config: QuietHoursConfig): String =
        "${formatMinuteOfDay(config.startMinuteOfDay)} - ${formatMinuteOfDay(config.endMinuteOfDay)}"
}
