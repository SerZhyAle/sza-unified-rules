package com.sza.pqcontrol.reader

import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.util.Locale

private val ReaderTimestampFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm", Locale.US)

/** Shows a wire ISO-8601 instant as local minutes; any other text is returned unchanged. */
fun formatReaderTimestamp(raw: String, zone: ZoneId = ZoneId.systemDefault()): String =
    try {
        OffsetDateTime.parse(raw.trim()).atZoneSameInstant(zone).format(ReaderTimestampFormat)
    } catch (_: DateTimeParseException) {
        raw
    }
