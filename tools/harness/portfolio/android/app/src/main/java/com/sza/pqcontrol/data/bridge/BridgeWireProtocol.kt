package com.sza.pqcontrol.data.bridge

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.zip.Deflater
import java.util.zip.DeflaterOutputStream
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream

object BridgeEndpoints {
    const val PAIR = "/v1/pair"
    const val COMMAND = "/v1/command"
    const val STREAM = "/v1/stream"
    const val HEALTH = "/v1/health"
}

enum class WireCompression(val flagByte: Byte, val wireName: String) {
    NONE(0, "none"),
    GZIP(1, "gzip"),
    DEFLATE(2, "deflate");

    companion object {
        fun fromFlagByte(flag: Int): WireCompression? = when (flag) {
            0 -> NONE
            1 -> GZIP
            2 -> DEFLATE
            else -> null
        }
    }
}

@Serializable
data class WireDoubleConfirmation(
    val firstId: String = "",
    val firstAtUtc: String = "",
    val secondId: String = "",
    val secondAtUtc: String = "",
    val targetWorkerId: String = "",
)

@Serializable
data class WireCommandEnvelope(
    val requestId: String = "",
    val controllerDeviceId: String = "",
    val verb: String = "",
    val args: Map<String, String> = emptyMap(),
    val issuedAtUtc: String = "",
    val ttlSeconds: Int = 60,
    val doubleConfirmation: WireDoubleConfirmation? = null,
)

@Serializable
data class WireSignedRequest(
    val envelope: WireCommandEnvelope = WireCommandEnvelope(),
    val signatureBase64: String = "",
    val keyFingerprint: String = "",
    val publicKeySpkiBase64: String = "",
)

@Serializable
data class WirePairingEnrollmentRequest(
    @SerialName("token")
    val pairingCode: String = "",
    val deviceId: String = "",
    val deviceName: String = "",
    val publicKeySpkiBase64: String = "",
)

@Serializable
data class WireStreamSubscribeRequest(
    val auth: WireSignedRequest = WireSignedRequest(),
    val topics: List<String> = emptyList(),
    val sinceSeq: Long? = null,
    val compression: String = "gzip",
)

@Serializable
data class WireRequest(
    val v: Int = 1,
    val endpoint: String = "",
    val pair: WirePairingEnrollmentRequest? = null,
    val command: WireSignedRequest? = null,
    val stream: WireStreamSubscribeRequest? = null,
    val auth: WireSignedRequest? = null,
)

@Serializable
data class WireEnrolledDevice(
    val deviceId: String = "",
    val deviceName: String = "",
    val keyFingerprint: String = "",
    val revoked: Boolean = false,
    val readOnlyGrant: String = "none",
    val everydayGrant: String = "none",
    val highRiskGrant: String = "none",
)

@Serializable
data class WirePairingResult(
    val succeeded: Boolean = false,
    val outcome: String = "not-permitted",
    val silentDrop: Boolean = false,
    val reason: String = "",
    val device: WireEnrolledDevice? = null,
)

@Serializable
data class WireCommandResult(
    val requestId: String = "",
    val outcome: String = "refused",
    val exitCode: Int = 1,
    val reason: String = "",
    val data: String? = null,
)

@Serializable
data class WireHealthStatus(
    val listening: Boolean = false,
    val boundPort: Int = 0,
    val certSha256Fingerprint: String = "",
    val spkiSha256Fingerprint: String = "",
    val activeConnections: Int = 0,
    val activeStreams: Int = 0,
    val serverTimeUtc: String = "",
)

@Serializable
data class WireResponse(
    val v: Int = 1,
    val endpoint: String = "",
    val ok: Boolean = false,
    val outcome: String = "refused",
    val exitCode: Int = 1,
    val reason: String = "",
    val pairResult: WirePairingResult? = null,
    val commandResult: WireCommandResult? = null,
    val health: WireHealthStatus? = null,
)

@Serializable
data class WireStreamEvent(
    val seq: Long = 0L,
    val topic: String = "",
    val eventType: String = "",
    val timestampUtc: String = "",
    val projectKey: String? = null,
    val entityId: String? = null,
    val dataJson: String = "{}",
)

@Serializable
data class WireStreamFrame(
    val type: String = "",
    val ok: Boolean? = null,
    val outcome: String? = null,
    val endpoint: String? = null,
    val exitCode: Int? = null,
    val seq: Long? = null,
    val oldestAvailableSeq: Long? = null,
    val latestSeq: Long? = null,
    val reason: String? = null,
    val event: WireStreamEvent? = null,
    val timestampUtc: String = "",
)

/**
 * 6-byte wire framing matching CANONR-0943 RemoteWireFraming:
 * byte[0] = protocol version (1)
 * byte[1] = flags (bits 0..1: 0=none, 1=gzip, 2=raw RFC 1951 deflate; upper 6 bits must be 0)
 * byte[2..5] = big-endian uint32 compressed body length
 */
object BridgeWireFraming {
    const val PROTOCOL_VERSION: Byte = 1
    const val HEADER_BYTES = 6
    const val MAX_COMMAND_PAYLOAD_BYTES = 65536
    const val MAX_WIRE_FRAME_BYTES = 131072
    const val MAX_DECOMPRESSED_FRAME_BYTES = 262144
    private const val COMPRESSION_MASK = 0x03
    private const val IO_BUFFER_BYTES = 4096

    fun compress(data: ByteArray, compression: WireCompression): ByteArray {
        return when (compression) {
            WireCompression.NONE -> data
            WireCompression.GZIP -> {
                val out = ByteArrayOutputStream()
                GZIPOutputStream(out).use { gzip ->
                    gzip.write(data)
                }
                out.toByteArray()
            }

            WireCompression.DEFLATE -> {
                // C# DeflateStream uses raw RFC 1951 deflate (nowrap = true), not zlib wrapper.
                val out = ByteArrayOutputStream()
                val deflater = Deflater(Deflater.DEFAULT_COMPRESSION, true)
                try {
                    DeflaterOutputStream(out, deflater).use { stream ->
                        stream.write(data)
                    }
                } finally {
                    deflater.end()
                }
                out.toByteArray()
            }
        }
    }

    fun decompress(
        data: ByteArray,
        compression: WireCompression,
        maxDecompressedBytes: Int = MAX_DECOMPRESSED_FRAME_BYTES,
    ): ByteArray {
        require(maxDecompressedBytes >= 0) { "maxDecompressedBytes must be non-negative." }
        if (compression == WireCompression.NONE) {
            if (data.size > maxDecompressedBytes) {
                throw IOException("Frame payload exceeds maximum allowed size.")
            }
            return data
        }

        val input = ByteArrayInputStream(data)
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(IO_BUFFER_BYTES)
        var inflater: Inflater? = null
        try {
            val stream: InputStream = when (compression) {
                WireCompression.GZIP -> GZIPInputStream(input)
                WireCompression.DEFLATE -> {
                    inflater = Inflater(true)
                    InflaterInputStream(input, inflater)
                }

                WireCompression.NONE -> input
            }
            stream.use { decompressor ->
                var total = 0L
                while (true) {
                    val read = decompressor.read(buffer)
                    if (read <= 0) break
                    total += read
                    if (total > maxDecompressedBytes) {
                        throw IOException("Decompressed frame exceeds maximum allowed size.")
                    }
                    out.write(buffer, 0, read)
                }
            }
        } finally {
            inflater?.end()
        }
        return out.toByteArray()
    }

    fun writeFrame(
        output: OutputStream,
        utf8Json: ByteArray,
        compression: WireCompression = WireCompression.NONE,
    ) {
        val body = compress(utf8Json, compression)
        if (body.size > MAX_WIRE_FRAME_BYTES) {
            throw IOException("Encoded frame exceeds maximum wire size.")
        }
        val length = body.size
        val header = ByteArray(HEADER_BYTES)
        header[0] = PROTOCOL_VERSION
        header[1] = (compression.flagByte.toInt() and COMPRESSION_MASK).toByte()
        header[2] = ((length ushr 24) and 0xFF).toByte()
        header[3] = ((length ushr 16) and 0xFF).toByte()
        header[4] = ((length ushr 8) and 0xFF).toByte()
        header[5] = (length and 0xFF).toByte()

        output.write(header)
        if (body.isNotEmpty()) {
            output.write(body)
        }
        output.flush()
    }

    fun readFrame(
        input: InputStream,
        maxWireBytes: Int = MAX_WIRE_FRAME_BYTES,
        maxDecompressedBytes: Int = MAX_DECOMPRESSED_FRAME_BYTES,
    ): Pair<ByteArray, WireCompression>? {
        val header = ByteArray(HEADER_BYTES)
        val first = input.read(header, 0, HEADER_BYTES)
        if (first < 0) return null
        if (first == 0) return null

        var readHeader = first
        while (readHeader < HEADER_BYTES) {
            val n = input.read(header, readHeader, HEADER_BYTES - readHeader)
            if (n < 0) throw EOFException("Truncated frame header.")
            readHeader += n
        }

        if (header[0] != PROTOCOL_VERSION) {
            throw IOException("Unsupported frame protocol version: ${header[0]}")
        }
        val rawFlags = header[1].toInt() and 0xFF
        if ((rawFlags and COMPRESSION_MASK.inv()) != 0) {
            throw IOException("Unknown frame header flags: $rawFlags")
        }
        val compression = WireCompression.fromFlagByte(rawFlags and COMPRESSION_MASK)
            ?: throw IOException("Unsupported frame compression flag: $rawFlags")

        val lengthLong = ((header[2].toLong() and 0xFFL) shl 24) or
            ((header[3].toLong() and 0xFFL) shl 16) or
            ((header[4].toLong() and 0xFFL) shl 8) or
            (header[5].toLong() and 0xFFL)
        if (lengthLong > maxWireBytes.toLong()) {
            throw IOException("Frame payload exceeds maximum wire size: $lengthLong")
        }

        val length = lengthLong.toInt()
        val body = ByteArray(length)
        var readTotal = 0
        while (readTotal < length) {
            val n = input.read(body, readTotal, length - readTotal)
            if (n < 0) throw EOFException("Truncated frame payload.")
            readTotal += n
        }
        val payload = decompress(body, compression, maxDecompressedBytes)
        return payload to compression
    }
}
