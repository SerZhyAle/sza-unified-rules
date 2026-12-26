package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.domain.model.BridgeEndpointConfig
import com.sza.pqcontrol.domain.model.PairingPayload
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
        nowEpochSec: Long = System.currentTimeMillis() / 1000L,
    ): PairingParseResult {
        val text = rawUri?.trim().orEmpty()
        if (text.isEmpty()) {
            return PairingParseResult.Invalid("URI привязки из QR пуст.")
        }
        if (!text.startsWith(PAIRING_URI_PREFIX)) {
            return PairingParseResult.Invalid("URI должен начинаться с $PAIRING_URI_PREFIX")
        }
        val query = text.substring(PAIRING_URI_PREFIX.length)
        if (query.isEmpty()) {
            return PairingParseResult.Invalid("URI привязки из QR не содержит параметров.")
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
                return PairingParseResult.Invalid("Некорректный параметр в URI привязки.")
            }
            val key = runCatching { percentDecode(pair.substring(0, eq)) }
                .getOrElse { return PairingParseResult.Invalid("Некорректная %-кодировка в имени параметра.") }
            val value = runCatching { percentDecode(pair.substring(eq + 1)) }
                .getOrElse { return PairingParseResult.Invalid("Некорректная %-кодировка в значении параметра.") }
            when (key) {
                "host" -> publicHost = value.trim()
                "lan" -> lanAddress = value.trim()
                "port" -> {
                    val parsedPort = value.toIntOrNull()
                    if (parsedPort == null || parsedPort !in BridgeEndpointConfig.MIN_PORT..BridgeEndpointConfig.MAX_PORT) {
                        return PairingParseResult.Invalid("Порт должен быть в диапазоне от 1024 до 65535.")
                    }
                    port = parsedPort
                }

                "fp" -> certFpRaw = value
                "spki" -> spkiFpRaw = value
                "token" -> pairingCode = value.trim()
                "exp" -> {
                    val parsedExp = value.toLongOrNull()
                        ?: return PairingParseResult.Invalid("Срок действия должен быть указан в секундах Unix epoch.")
                    expEpochSec = parsedExp
                }
            }
        }

        if (port == 0) {
            return PairingParseResult.Invalid("В URI привязки отсутствует корректный порт.")
        }
        if (publicHost.isEmpty() && lanAddress.isEmpty()) {
            return PairingParseResult.Invalid("URI привязки должен содержать статический хост или адрес LAN.")
        }
        if (publicHost.isNotEmpty() && !BridgeEndpointConfig.isSafeHost(publicHost)) {
            return PairingParseResult.Invalid("Внешний хост содержит недопустимые символы.")
        }
        if (lanAddress.isNotEmpty() && !BridgeEndpointConfig.isSafeHost(lanAddress)) {
            return PairingParseResult.Invalid("Адрес LAN содержит недопустимые символы.")
        }
        val certFp = TlsPinValidator.normalizeSha256Hex(certFpRaw)
            ?: return PairingParseResult.Invalid("Отпечаток SHA-256 сертификата должен содержать 64 hex-символа.")
        val spkiFp = if (spkiFpRaw.isBlank()) {
            ""
        } else {
            TlsPinValidator.normalizeSha256Hex(spkiFpRaw)
                ?: return PairingParseResult.Invalid("Отпечаток SPKI SHA-256 должен содержать 64 hex-символа.")
        }
        if (pairingCode.isEmpty()) {
            return PairingParseResult.Invalid("Отсутствует код привязки.")
        }
        val exp = expEpochSec
            ?: return PairingParseResult.Invalid("Отсутствует срок действия кода привязки.")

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
        nowEpochSec: Long = System.currentTimeMillis() / 1000L,
    ): PairingParseResult {
        val cleanPublic = publicHost.trim()
        val cleanLan = lanAddress.trim()
        if (cleanPublic.isEmpty() && cleanLan.isEmpty()) {
            return PairingParseResult.Invalid("Укажите статический IP/хост или локальный адрес LAN.")
        }
        if (cleanPublic.isNotEmpty() && !BridgeEndpointConfig.isSafeHost(cleanPublic)) {
            return PairingParseResult.Invalid("Статический IP или хост содержит недопустимые символы.")
        }
        if (cleanLan.isNotEmpty() && !BridgeEndpointConfig.isSafeHost(cleanLan)) {
            return PairingParseResult.Invalid("Адрес LAN содержит недопустимые символы.")
        }
        val port = portText.trim().toIntOrNull()
        if (port == null || port !in BridgeEndpointConfig.MIN_PORT..BridgeEndpointConfig.MAX_PORT) {
            return PairingParseResult.Invalid("Проброшенный порт должен быть числом от 1024 до 65535.")
        }
        val certFp = TlsPinValidator.normalizeSha256Hex(certFingerprint)
            ?: return PairingParseResult.Invalid("Отпечаток SHA-256 сертификата должен содержать 64 hex-символа.")
        val spkiFp = if (spkiFingerprint.isBlank()) {
            ""
        } else {
            TlsPinValidator.normalizeSha256Hex(spkiFingerprint)
                ?: return PairingParseResult.Invalid("Отпечаток SPKI SHA-256 должен содержать 64 hex-символа.")
        }
        val cleanCode = pairingCode.trim()
        if (cleanCode.isEmpty()) {
            return PairingParseResult.Invalid("Введите одноразовый код привязки из PQShell.")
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
