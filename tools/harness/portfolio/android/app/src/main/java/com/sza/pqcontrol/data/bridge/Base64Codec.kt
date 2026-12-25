package com.sza.pqcontrol.data.bridge

/**
 * Pure Kotlin RFC 4648 standard Base64 encoder/decoder.
 * Avoids the API 26+ JDK Base64 encoder so minSdk 24 stays NewApi-clean without extra dependencies.
 */
object Base64Codec {
    private const val ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    private val decodeTable = IntArray(128) { -1 }.apply {
        for (i in ALPHABET.indices) {
            this[ALPHABET[i].code] = i
        }
    }

    fun encode(input: ByteArray): String {
        if (input.isEmpty()) return ""
        val out = StringBuilder(((input.size + 2) / 3) * 4)
        var i = 0
        while (i < input.size) {
            val b0 = input[i].toInt() and 0xFF
            val hasB1 = i + 1 < input.size
            val hasB2 = i + 2 < input.size
            val b1 = if (hasB1) input[i + 1].toInt() and 0xFF else 0
            val b2 = if (hasB2) input[i + 2].toInt() and 0xFF else 0

            val triplet = (b0 shl 16) or (b1 shl 8) or b2
            out.append(ALPHABET[(triplet ushr 18) and 0x3F])
            out.append(ALPHABET[(triplet ushr 12) and 0x3F])
            out.append(if (hasB1) ALPHABET[(triplet ushr 6) and 0x3F] else '=')
            out.append(if (hasB2) ALPHABET[triplet and 0x3F] else '=')
            i += 3
        }
        return out.toString()
    }

    fun decode(input: String): ByteArray {
        val cleaned = buildString(input.length) {
            for (ch in input) {
                if (ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n') {
                    append(ch)
                }
            }
        }
        if (cleaned.isEmpty()) return ByteArray(0)
        if (cleaned.length % 4 != 0) {
            throw IllegalArgumentException("Invalid Base64 length.")
        }
        var padding = 0
        if (cleaned.endsWith("==")) {
            padding = 2
        } else if (cleaned.endsWith("=")) {
            padding = 1
        }
        val outLen = (cleaned.length / 4) * 3 - padding
        val out = ByteArray(outLen)
        var outIndex = 0
        var i = 0
        while (i < cleaned.length) {
            val c0 = decodeChar(cleaned[i])
            val c1 = decodeChar(cleaned[i + 1])
            val ch2 = cleaned[i + 2]
            val ch3 = cleaned[i + 3]
            val c2 = if (ch2 == '=') 0 else decodeChar(ch2)
            val c3 = if (ch3 == '=') 0 else decodeChar(ch3)
            if (ch2 == '=' && ch3 != '=') {
                throw IllegalArgumentException("Invalid Base64 padding.")
            }
            val triplet = (c0 shl 18) or (c1 shl 12) or (c2 shl 6) or c3
            if (outIndex < outLen) out[outIndex++] = ((triplet ushr 16) and 0xFF).toByte()
            if (outIndex < outLen) out[outIndex++] = ((triplet ushr 8) and 0xFF).toByte()
            if (outIndex < outLen) out[outIndex++] = (triplet and 0xFF).toByte()
            i += 4
        }
        return out
    }

    private fun decodeChar(ch: Char): Int {
        val code = ch.code
        if (code < 0 || code >= decodeTable.size) {
            throw IllegalArgumentException("Invalid Base64 character.")
        }
        val value = decodeTable[code]
        if (value < 0) {
            throw IllegalArgumentException("Invalid Base64 character.")
        }
        return value
    }
}
