package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import java.net.InetSocketAddress
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

data class BridgeCertificatePin(
    val certSha256: String,
    val spkiSha256: String = "",
)

sealed interface PinVerificationResult {
    data object Matched : PinVerificationResult
    data class Mismatch(val reason: String) : PinVerificationResult
}

class PinMismatchException(message: String) : CertificateException(message)

/**
 * Constant-time SHA-256 certificate and SPKI fingerprint validator for pinned PQShell TLS connections.
 */
object TlsPinValidator {
    private const val SHA256_HEX_LENGTH = 64

    fun normalizeSha256Hex(raw: String?): String? {
        if (raw == null) return null
        val cleaned = buildString(raw.length) {
            for (ch in raw.trim()) {
                if (ch != ':' && ch != ' ' && ch != '-') {
                    append(ch.lowercaseChar())
                }
            }
        }
        if (cleaned.length != SHA256_HEX_LENGTH) return null
        for (ch in cleaned) {
            val isHex = ch in '0'..'9' || ch in 'a'..'f'
            if (!isHex) return null
        }
        return cleaned
    }

    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val hexChars = "0123456789abcdef"
        val out = CharArray(digest.size * 2)
        for (i in digest.indices) {
            val v = digest[i].toInt() and 0xFF
            out[i * 2] = hexChars[v ushr 4]
            out[i * 2 + 1] = hexChars[v and 0x0F]
        }
        return String(out)
    }

    fun verifyCertificateDer(
        certDer: ByteArray,
        spkiDer: ByteArray,
        pin: BridgeCertificatePin,
        appText: AppText,
    ): PinVerificationResult {
        val hasCertPin = pin.certSha256.isNotBlank()
        val hasSpkiPin = pin.spkiSha256.isNotBlank()
        if (!hasCertPin && !hasSpkiPin) {
            return PinVerificationResult.Mismatch(appText.get(R.string.bridge_pin_not_configured))
        }

        if (hasCertPin) {
            val expectedCert = normalizeSha256Hex(pin.certSha256)
                ?: return PinVerificationResult.Mismatch(appText.get(R.string.bridge_pin_cert_invalid))
            val actualCert = sha256Hex(certDer)
            if (!constantTimeEqualsAscii(actualCert, expectedCert)) {
                return PinVerificationResult.Mismatch(appText.get(R.string.bridge_pin_cert_mismatch))
            }
        }

        if (hasSpkiPin) {
            val expectedSpki = normalizeSha256Hex(pin.spkiSha256)
                ?: return PinVerificationResult.Mismatch(appText.get(R.string.bridge_pin_spki_invalid))
            val actualSpki = sha256Hex(spkiDer)
            if (!constantTimeEqualsAscii(actualSpki, expectedSpki)) {
                return PinVerificationResult.Mismatch(appText.get(R.string.bridge_pin_spki_mismatch))
            }
        }

        return PinVerificationResult.Matched
    }

    fun verifyX509Certificate(
        cert: X509Certificate,
        pin: BridgeCertificatePin,
        appText: AppText,
    ): PinVerificationResult {
        return verifyCertificateDer(
            certDer = cert.encoded,
            spkiDer = cert.publicKey.encoded,
            pin = pin,
            appText = appText,
        )
    }

    fun filterAllowedTlsProtocols(supportedProtocols: Array<String>): Array<String> {
        val allowed = mutableListOf<String>()
        if (supportedProtocols.contains("TLSv1.3")) {
            allowed.add("TLSv1.3")
        }
        if (supportedProtocols.contains("TLSv1.2")) {
            allowed.add("TLSv1.2")
        }
        return allowed.toTypedArray()
    }

    internal fun constantTimeEqualsAscii(left: String, right: String): Boolean {
        return MessageDigest.isEqual(
            left.toByteArray(Charsets.US_ASCII),
            right.toByteArray(Charsets.US_ASCII),
        )
    }
}

class PinnedBridgeTrustManager(
    private val pin: BridgeCertificatePin,
    private val appText: AppText,
) : X509TrustManager {
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        throw CertificateException(appText.get(R.string.bridge_tls_client_cert_unsupported))
    }

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        if (chain.isNullOrEmpty()) {
            throw PinMismatchException(appText.get(R.string.bridge_tls_server_no_cert))
        }
        val leaf = chain[0]
        when (val verdict = TlsPinValidator.verifyX509Certificate(leaf, pin, appText)) {
            PinVerificationResult.Matched -> Unit
            is PinVerificationResult.Mismatch -> throw PinMismatchException(verdict.reason)
        }
    }

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
}

object PinnedTlsSocketFactory {
    fun connectPinnedSocket(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
        appText: AppText,
    ): SSLSocket {
        val sslContext = SSLContext.getInstance("TLS")
        val trustManager = PinnedBridgeTrustManager(pin, appText)
        sslContext.init(null, arrayOf<TrustManager>(trustManager), SecureRandom())

        val rawSocket = Socket()
        try {
            rawSocket.tcpNoDelay = true
            rawSocket.connect(InetSocketAddress(host, port), connectTimeoutMs)
            rawSocket.soTimeout = readTimeoutMs

            val sslSocket = sslContext.socketFactory.createSocket(rawSocket, host, port, true) as SSLSocket
            val protocols = TlsPinValidator.filterAllowedTlsProtocols(sslSocket.supportedProtocols)
            if (protocols.isEmpty()) {
                sslSocket.close()
                throw SSLHandshakeException(appText.get(R.string.bridge_tls_no_supported_protocols))
            }
            sslSocket.enabledProtocols = protocols
            sslSocket.soTimeout = readTimeoutMs
            sslSocket.startHandshake()

            val peerCerts = sslSocket.session.peerCertificates
            if (peerCerts.isEmpty() || peerCerts[0] !is X509Certificate) {
                sslSocket.close()
                throw PinMismatchException(appText.get(R.string.bridge_tls_no_x509_cert))
            }
            val verdict = TlsPinValidator.verifyX509Certificate(peerCerts[0] as X509Certificate, pin, appText)
            if (verdict is PinVerificationResult.Mismatch) {
                sslSocket.close()
                throw PinMismatchException(verdict.reason)
            }
            return sslSocket
        } catch (ex: Exception) {
            runCatching { rawSocket.close() }
            unwrapPinMismatch(ex)?.let { throw it }
            throw ex
        }
    }

    private fun unwrapPinMismatch(error: Throwable): PinMismatchException? {
        var current: Throwable? = error
        var depth = 0
        while (current != null && depth < 8) {
            if (current is PinMismatchException) return current
            current = current.cause
            depth++
        }
        return null
    }
}
