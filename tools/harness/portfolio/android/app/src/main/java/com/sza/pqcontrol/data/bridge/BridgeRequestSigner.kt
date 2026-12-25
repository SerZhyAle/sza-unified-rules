package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.DoubleConfirmationProof
import java.io.ByteArrayOutputStream
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID

/**
 * Builds length-prefixed canonical payloads and ECDSA P-256 IEEE P1363 signatures matching
 * CANONR-0943 RemoteRequestAuthenticator.BuildCanonicalPayload byte for byte.
 */
object BridgeRequestSigner {
    const val DOMAIN_TAG = "pqshell-remote-v1"
    const val SETUP_PREFIX = "setup "

    private val dotNetRoundTripUtcFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'0000+00:00'", Locale.US)

    fun normalizeVerb(verb: String): String {
        val trimmed = verb.trim().lowercase(Locale.US)
        if (trimmed.isEmpty()) return ""
        return trimmed.split(' ', '\t')
            .filter { it.isNotEmpty() }
            .joinToString(" ")
    }

    fun isForbiddenSetupVerb(verb: String): Boolean {
        val normalized = normalizeVerb(verb)
        return normalized == "setup" || normalized.startsWith(SETUP_PREFIX)
    }

    fun formatDotNetRoundTripUtc(epochMs: Long): String {
        return Instant.ofEpochMilli(epochMs)
            .atOffset(ZoneOffset.UTC)
            .format(dotNetRoundTripUtcFormatter)
    }

    fun buildCanonicalPayload(envelope: WireCommandEnvelope): ByteArray {
        val out = ByteArrayOutputStream()
        writeField(out, DOMAIN_TAG)
        writeField(out, envelope.requestId)
        writeField(out, envelope.controllerDeviceId)
        writeField(out, normalizeVerb(envelope.verb))
        writeField(out, envelope.issuedAtUtc)
        writeField(out, envelope.ttlSeconds.toString())

        val sortedKeys = envelope.args.keys.sorted()
        writeField(out, sortedKeys.size.toString())
        for (key in sortedKeys) {
            writeField(out, key)
            writeField(out, envelope.args[key].orEmpty())
        }

        val dc = envelope.doubleConfirmation
        if (dc == null) {
            writeField(out, "0")
        } else {
            writeField(out, "1")
            writeField(out, dc.firstId)
            writeField(out, dc.firstAtUtc)
            writeField(out, dc.secondId)
            writeField(out, dc.secondAtUtc)
            writeField(out, dc.targetWorkerId)
        }
        return out.toByteArray()
    }

    fun signCommand(
        deviceId: String,
        verb: String,
        args: Map<String, String>,
        keyProvider: DeviceKeyProvider,
        nowEpochMs: Long = System.currentTimeMillis(),
        ttlSeconds: Int = 60,
        requestId: String = UUID.randomUUID().toString(),
        doubleConfirmation: DoubleConfirmationProof? = null,
    ): WireSignedRequest {
        val normalizedVerb = normalizeVerb(verb)
        if (isForbiddenSetupVerb(normalizedVerb)) {
            throw SecurityException("Local setup verbs cannot be invoked remotely.")
        }
        val wireDc = doubleConfirmation?.let { proof ->
            WireDoubleConfirmation(
                firstId = proof.firstId,
                firstAtUtc = formatDotNetRoundTripUtc(proof.firstAtEpochMs),
                secondId = proof.secondId,
                secondAtUtc = formatDotNetRoundTripUtc(proof.secondAtEpochMs),
                targetWorkerId = proof.targetWorkerId,
            )
        }
        val envelope = WireCommandEnvelope(
            requestId = requestId,
            controllerDeviceId = deviceId,
            verb = normalizedVerb,
            args = args,
            issuedAtUtc = formatDotNetRoundTripUtc(nowEpochMs),
            ttlSeconds = ttlSeconds,
            doubleConfirmation = wireDc,
        )
        val encodedSize = AtomicJsonFileSupport.json
            .encodeToString(WireCommandEnvelope.serializer(), envelope)
            .toByteArray(Charsets.UTF_8)
            .size
        if (encodedSize > BridgeWireFraming.MAX_COMMAND_PAYLOAD_BYTES) {
            throw IllegalArgumentException("Command payload exceeds ${BridgeWireFraming.MAX_COMMAND_PAYLOAD_BYTES} bytes.")
        }

        val keyInfo = keyProvider.ensureKeyPair()
        val canonical = buildCanonicalPayload(envelope)
        val signature = keyProvider.signCanonicalPayload(canonical)
        return WireSignedRequest(
            envelope = envelope,
            signatureBase64 = Base64Codec.encode(signature),
            keyFingerprint = keyInfo.spkiSha256Fingerprint,
            publicKeySpkiBase64 = "",
        )
    }

    private fun writeField(out: ByteArrayOutputStream, value: String) {
        val utf8 = value.toByteArray(Charsets.UTF_8)
        val prefix = "${utf8.size}:".toByteArray(Charsets.US_ASCII)
        out.write(prefix)
        out.write(utf8)
        out.write('\n'.code)
    }
}
