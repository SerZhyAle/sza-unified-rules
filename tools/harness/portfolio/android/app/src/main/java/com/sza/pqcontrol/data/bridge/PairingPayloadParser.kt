package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.BridgeEndpointConfig
import com.sza.pqcontrol.domain.model.PairingPayload
import com.sza.pqcontrol.domain.text.AppText
import java.io.ByteArrayOutputStream

sealed interface PairingParseResult {
    data class Valid(val payload: PairingPayload) : PairingParseResult
    data class Expired(val payload: PairingPayload) : PairingParseResult
    data class Invalid(val reason: String) : PairingParseResult
}

/**
 * Parses PQShell pairing QR URIs ("pqshell-pair://v1?..") and validates manual pairing inputs.
 * Matches CANONR-0943 RemotePairingService.TryParsePairingUri wire parameters.
 */
object PairingPayloadParser {
    const val PAIRING_URI_PREFIX = "pqshell-pair://v1?"
    const val DEFAULT_MANUAL_TTL_SECONDS = 120L

    fun parseUri(
        rawUri: String?,
        appText: AppText,
        nowEpochSec: Long = System.currentTimeMillis() / 1000L,
    ): PairingParseResult {
        val text = rawUri?.trim().orEmpty()
        if (text.isEmpty()) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_uri_empty))
        }
        if (!text.startsWith(PAIRING_URI_PREFIX)) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_uri_prefix, PAIRING_URI_PREFIX))
        }
        val query = text.substring(PAIRING_URI_PREFIX.length)
        if (query.isEmpty()) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_uri_no_params))
        }

        var publicHost = ""
        var lanAddress = ""
        var port = 0
        var certFpRaw = ""
        var spkiFpRaw = ""
        var pairingCode = ""
        var expEpochSec: Long? = null

        for (pair in query.split('&')) {
            if (pair.isEmpty()) continue
            val eq = pair.indexOf('=')
            if (eq <= 0) {
                return PairingParseResult.Invalid(appText.get(R.string.pairing_error_uri_malformed_param))
            }
            val key = runCatching { percentDecode(pair.substring(0, eq)) }
                .getOrElse { return PairingParseResult.Invalid(appText.get(R.string.pairing_error_uri_bad_key_encoding)) }
            val value = runCatching { percentDecode(pair.substring(eq + 1)) }
                .getOrElse { return PairingParseResult.Invalid(appText.get(R.string.pairing_error_uri_bad_value_encoding)) }
            when (key) {
                "host" -> publicHost = value.trim()
                "lan" -> lanAddress = value.trim()
                "port" -> {
                    val parsedPort = value.toIntOrNull()
                    if (parsedPort == null || parsedPort !in BridgeEndpointConfig.MIN_PORT..BridgeEndpointConfig.MAX_PORT) {
                        return PairingParseResult.Invalid(appText.get(R.string.pairing_error_port_range))
                    }
                    port = parsedPort
                }

                "fp" -> certFpRaw = value
                "spki" -> spkiFpRaw = value
                "token" -> pairingCode = value.trim()
                "exp" -> {
                    val parsedExp = value.toLongOrNull()
                        ?: return PairingParseResult.Invalid(appText.get(R.string.pairing_error_exp_invalid))
                    expEpochSec = parsedExp
                }
            }
        }

        if (port == 0) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_uri_missing_port))
        }
        if (publicHost.isEmpty() && lanAddress.isEmpty()) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_uri_missing_host))
        }
        if (publicHost.isNotEmpty() && !BridgeEndpointConfig.isSafeHost(publicHost)) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_public_host_invalid))
        }
        if (lanAddress.isNotEmpty() && !BridgeEndpointConfig.isSafeHost(lanAddress)) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_lan_invalid))
        }
        val certFp = TlsPinValidator.normalizeSha256Hex(certFpRaw)
            ?: return PairingParseResult.Invalid(appText.get(R.string.pairing_error_cert_fp_length))
        val spkiFp = if (spkiFpRaw.isBlank()) {
            ""
        } else {
            TlsPinValidator.normalizeSha256Hex(spkiFpRaw)
                ?: return PairingParseResult.Invalid(appText.get(R.string.pairing_error_spki_fp_length))
        }
        if (pairingCode.isEmpty()) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_code_missing))
        }
        val exp = expEpochSec
            ?: return PairingParseResult.Invalid(appText.get(R.string.pairing_error_exp_missing))

        val payload = PairingPayload(
            publicHost = publicHost,
            lanAddress = lanAddress,
            port = port,
            certSha256Fingerprint = certFp,
            spkiSha256Fingerprint = spkiFp,
            pairingCode = pairingCode,
            expiresAtEpochSec = exp,
        )
        return if (nowEpochSec > exp) {
            PairingParseResult.Expired(payload)
        } else {
            PairingParseResult.Valid(payload)
        }
    }

    fun validateManualInput(
        publicHost: String,
        lanAddress: String,
        portText: String,
        certFingerprint: String,
        spkiFingerprint: String = "",
        pairingCode: String,
        appText: AppText,
        nowEpochSec: Long = System.currentTimeMillis() / 1000L,
    ): PairingParseResult {
        val cleanPublic = publicHost.trim()
        val cleanLan = lanAddress.trim()
        if (cleanPublic.isEmpty() && cleanLan.isEmpty()) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_manual_host_required))
        }
        if (cleanPublic.isNotEmpty() && !BridgeEndpointConfig.isSafeHost(cleanPublic)) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_manual_host_invalid))
        }
        if (cleanLan.isNotEmpty() && !BridgeEndpointConfig.isSafeHost(cleanLan)) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_lan_invalid))
        }
        val port = portText.trim().toIntOrNull()
        if (port == null || port !in BridgeEndpointConfig.MIN_PORT..BridgeEndpointConfig.MAX_PORT) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_manual_port_range))
        }
        val certFp = TlsPinValidator.normalizeSha256Hex(certFingerprint)
            ?: return PairingParseResult.Invalid(appText.get(R.string.pairing_error_cert_fp_length))
        val spkiFp = if (spkiFingerprint.isBlank()) {
            ""
        } else {
            TlsPinValidator.normalizeSha256Hex(spkiFingerprint)
                ?: return PairingParseResult.Invalid(appText.get(R.string.pairing_error_spki_fp_length))
        }
        val cleanCode = pairingCode.trim()
        if (cleanCode.isEmpty()) {
            return PairingParseResult.Invalid(appText.get(R.string.pairing_error_manual_code_required))
        }
        return PairingParseResult.Valid(
            PairingPayload(
                publicHost = cleanPublic,
                lanAddress = cleanLan,
                port = port,
                certSha256Fingerprint = certFp,
                spkiSha256Fingerprint = spkiFp,
                pairingCode = cleanCode,
                expiresAtEpochSec = nowEpochSec + DEFAULT_MANUAL_TTL_SECONDS,
            ),
        )
    }

    private fun percentDecode(value: String): String {
        val out = ByteArrayOutputStream(value.length)
        var i = 0
        while (i < value.length) {
            val ch = value[i]
            if (ch == '%') {
                if (i + 2 >= value.length) {
                    throw IllegalArgumentException("Incomplete percent escape.")
                }
                val hi = hexDigit(value[i + 1])
                val lo = hexDigit(value[i + 2])
                if (hi < 0 || lo < 0) {
                    throw IllegalArgumentException("Invalid percent escape.")
                }
                out.write((hi shl 4) or lo)
                i += 3
            } else {
                val bytes = ch.toString().toByteArray(Charsets.UTF_8)
                out.write(bytes)
                i++
            }
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }

    private fun hexDigit(ch: Char): Int = when (ch) {
        in '0'..'9' -> ch - '0'
        in 'a'..'f' -> 10 + (ch - 'a')
        in 'A'..'F' -> 10 + (ch - 'A')
        else -> -1
    }
}
