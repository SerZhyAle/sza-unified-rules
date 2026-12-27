package com.sza.pqcontrol

import com.sza.pqcontrol.reader.formatReaderTimestamp
import java.time.ZoneId
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Test

class ReaderTimestampTest {

    @Test
    fun isoInstantIsShownAsMinutesOfTheGivenZone() {
        assertEquals("2026-12-26 21:45", formatReaderTimestamp("2026-12-26T18:45:30Z", ZoneOffset.ofHours(3)))
        assertEquals("2026-12-27 01:10", formatReaderTimestamp("2026-12-26T23:10:00.1234567+00:00", ZoneOffset.ofHours(2)))
        assertEquals("2026-12-26 10:00", formatReaderTimestamp(" 2026-12-26T12:00:00+02:00 ", ZoneId.of("UTC")))
    }

    @Test
    fun nonIsoTextIsReturnedUnchanged() {
        for (raw in listOf("", "  ", "yesterday", "26-12-26 17:00", "2026-12-26", "2026-12-26T18:45:30")) {
            assertEquals(raw, formatReaderTimestamp(raw, ZoneOffset.UTC))
        }
    }
}
