package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.Base64Codec
import com.sza.pqcontrol.data.bridge.BridgeCertificatePin
import com.sza.pqcontrol.data.bridge.BridgeRequestSigner
import com.sza.pqcontrol.data.bridge.BridgeWireFraming
import com.sza.pqcontrol.data.bridge.EcdsaSignatureFormat
import com.sza.pqcontrol.data.bridge.InMemoryEcdsaKeyProvider
import com.sza.pqcontrol.data.bridge.PinMismatchException
import com.sza.pqcontrol.data.bridge.PinVerificationResult
import com.sza.pqcontrol.data.bridge.PinnedBridgeTrustManager
import com.sza.pqcontrol.data.bridge.TlsPinValidator
import com.sza.pqcontrol.data.bridge.WireCommandEnvelope
import com.sza.pqcontrol.data.bridge.WireCompression
import com.sza.pqcontrol.domain.model.DoubleConfirmationProof
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.security.KeyFactory
import java.security.Signature
import java.security.spec.X509EncodedKeySpec

class TlsPinningAndSigningTest {
    private val ruText = XmlAppText("values-ru")

    @Test
    fun certAndSpkiPinValidatorMatchesAndFailsClosed() {
        val certBytes = "sample-cert-der-bytes".toByteArray(Charsets.UTF_8)
        val spkiBytes = "sample-spki-der-bytes".toByteArray(Charsets.UTF_8)
        val certHash = TlsPinValidator.sha256Hex(certBytes)
        val spkiHash = TlsPinValidator.sha256Hex(spkiBytes)

        val matched = TlsPinValidator.verifyCertificateDer(
            certBytes,
            spkiBytes,
            BridgeCertificatePin(
                certSha256 = certHash.chunked(2).joinToString(":").uppercase(),
                spkiSha256 = spkiHash,
            ),
            ruText,
        )
        assertEquals(PinVerificationResult.Matched, matched)

        val badCert = TlsPinValidator.verifyCertificateDer(
            "tampered".toByteArray(Charsets.UTF_8),
            spkiBytes,
            BridgeCertificatePin(certSha256 = certHash, spkiSha256 = spkiHash),
            ruText,
        )
        assertTrue(badCert is PinVerificationResult.Mismatch)

        val badSpki = TlsPinValidator.verifyCertificateDer(
            certBytes,
            "tampered-spki".toByteArray(Charsets.UTF_8),
            BridgeCertificatePin(certSha256 = certHash, spkiSha256 = spkiHash),
            ruText,
        )
        assertTrue(badSpki is PinVerificationResult.Mismatch)

        val emptyPin = TlsPinValidator.verifyCertificateDer(
            certBytes,
            spkiBytes,
            BridgeCertificatePin(certSha256 = "", spkiSha256 = ""),
            ruText,
        )
        assertTrue(emptyPin is PinVerificationResult.Mismatch)

        val tm = PinnedBridgeTrustManager(BridgeCertificatePin(certSha256 = certHash), ruText)
        try {
            tm.checkServerTrusted(emptyArray(), "ECDHE_ECDSA")
            fail("Expected PinMismatchException for empty certificate chain")
        } catch (_: PinMismatchException) {
            // expected
        }

        val filtered = TlsPinValidator.filterAllowedTlsProtocols(arrayOf("SSLv3", "TLSv1", "TLSv1.1", "TLSv1.2", "TLSv1.3"))
        assertArrayEquals(arrayOf("TLSv1.3", "TLSv1.2"), filtered)
    }

    @Test
    fun canonicalPayloadAndEcdsaP1363SignatureMatchSpec() {
        val envelope = WireCommandEnvelope(
            requestId = "req-1",
            controllerDeviceId = "android-1",
            verb = "Worker   Kill",
            args = linkedMapOf("z" to "last", "a" to "first"),
            issuedAtUtc = BridgeRequestSigner.formatDotNetRoundTripUtc(1_798_000_000_123L),
            ttlSeconds = 60,
        )
        assertTrue(envelope.issuedAtUtc.endsWith(".1230000+00:00"))
        val canonicalText = String(BridgeRequestSigner.buildCanonicalPayload(envelope), Charsets.UTF_8)
        assertTrue(canonicalText.startsWith("17:pqshell-remote-v1\n"))
        assertTrue(canonicalText.contains("11:worker kill\n"))
        val idxA = canonicalText.indexOf("1:a\n5:first\n")
        val idxZ = canonicalText.indexOf("1:z\n4:last\n")
        assertTrue(idxA in 1 until idxZ)
        assertTrue(canonicalText.endsWith("1:0\n"))

        val keys = InMemoryEcdsaKeyProvider()
        val signed = BridgeRequestSigner.signCommand(
            deviceId = "android-1",
            verb = "worker kill",
            args = mapOf("worker" to "slot-1", "confirm-first" to "c1", "confirm-second" to "c2"),
            keyProvider = keys,
            nowEpochMs = 1_798_000_005_000L,
            doubleConfirmation = DoubleConfirmationProof("c1", 1_798_000_000_000L, "c2", 1_798_000_002_000L, "slot-1"),
        )
        val rawSig = Base64Codec.decode(signed.signatureBase64)
        assertEquals(64, rawSig.size)

        val pubKeyInfo = keys.getPublicKeyInfo()!!
        val spkiBytes = Base64Codec.decode(pubKeyInfo.spkiBase64)
        val pubKey = KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(spkiBytes))
        val verifier = Signature.getInstance("SHA256withECDSA")
        verifier.initVerify(pubKey)
        verifier.update(BridgeRequestSigner.buildCanonicalPayload(signed.envelope))
        assertTrue(verifier.verify(EcdsaSignatureFormat.ieeeP1363ToDer(rawSig)))
    }

    @Test
    fun wireFramingRoundTripsNoneGzipAndRawDeflateAndRejectsInvalidFrames() {
        val sample = "{\"type\":\"event\",\"seq\":42,\"payload\":\"hello-bridge-stream\"}".toByteArray(Charsets.UTF_8)
        for (mode in WireCompression.entries) {
            val out = ByteArrayOutputStream()
            BridgeWireFraming.writeFrame(out, sample, mode)
            val bytes = out.toByteArray()
            assertEquals(1, bytes[0].toInt())
            assertEquals(mode.flagByte, bytes[1])
            val decoded = BridgeWireFraming.readFrame(ByteArrayInputStream(bytes))
            assertArrayEquals(sample, decoded!!.first)
            assertEquals(mode, decoded.second)
        }

        assertNull(BridgeWireFraming.readFrame(ByteArrayInputStream(ByteArray(0))))

        try {
            BridgeWireFraming.readFrame(ByteArrayInputStream(byteArrayOf(2, 0, 0, 0, 0, 0)))
            fail("Expected IOException for unsupported protocol version")
        } catch (_: IOException) {
            // expected
        }

        try {
            BridgeWireFraming.readFrame(ByteArrayInputStream(byteArrayOf(1, 0x08, 0, 0, 0, 0)))
            fail("Expected IOException for unknown flags")
        } catch (_: IOException) {
            // expected
        }

        try {
            BridgeWireFraming.readFrame(ByteArrayInputStream(byteArrayOf(1, 0, 0, 0, 0, 10, 1, 2)))
            fail("Expected EOFException for truncated payload")
        } catch (_: EOFException) {
            // expected
        }
    }
}
