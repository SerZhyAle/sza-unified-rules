package com.sza.pqcontrol.data.bridge

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.ByteArrayOutputStream
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.security.spec.PKCS8EncodedKeySpec

data class DevicePublicKeyInfo(
    val spkiBase64: String,
    val spkiSha256Fingerprint: String,
)

interface DeviceKeyProvider {
    fun ensureKeyPair(): DevicePublicKeyInfo
    fun getPublicKeyInfo(): DevicePublicKeyInfo?
    fun signCanonicalPayload(canonicalBytes: ByteArray): ByteArray
    fun deleteKeyPair()
}

/**
 * Converts between JCA ASN.1 DER ECDSA signatures and fixed 64-byte IEEE P1363 (r || s)
 * matching CANONR-0943 RemoteRequestAuthenticator.
 */
object EcdsaSignatureFormat {
    const val P256_COORDINATE_BYTES = 32
    const val P256_IEEE_P1363_BYTES = 64

    fun derToIeeeP1363(derSignature: ByteArray, coordinateSize: Int = P256_COORDINATE_BYTES): ByteArray {
        if (derSignature.size < 8 || derSignature[0].toInt() != 0x30) {
            throw IllegalArgumentException("Invalid DER ECDSA signature header.")
        }
        var offset = 1
        val seqLen = readDerLength(derSignature, offset)
        offset = seqLen.nextOffset
        if (offset + seqLen.length > derSignature.size) {
            throw IllegalArgumentException("Truncated DER ECDSA sequence.")
        }

        if (offset >= derSignature.size || derSignature[offset].toInt() != 0x02) {
            throw IllegalArgumentException("Missing DER integer tag for r.")
        }
        offset++
        val rLen = readDerLength(derSignature, offset)
        offset = rLen.nextOffset
        val rBytes = derSignature.copyOfRange(offset, offset + rLen.length)
        offset += rLen.length

        if (offset >= derSignature.size || derSignature[offset].toInt() != 0x02) {
            throw IllegalArgumentException("Missing DER integer tag for s.")
        }
        offset++
        val sLen = readDerLength(derSignature, offset)
        offset = sLen.nextOffset
        val sBytes = derSignature.copyOfRange(offset, offset + sLen.length)

        val result = ByteArray(coordinateSize * 2)
        copyUnsignedFixed(rBytes, result, 0, coordinateSize)
        copyUnsignedFixed(sBytes, result, coordinateSize, coordinateSize)
        return result
    }

    fun ieeeP1363ToDer(p1363: ByteArray, coordinateSize: Int = P256_COORDINATE_BYTES): ByteArray {
        require(p1363.size == coordinateSize * 2) {
            "Expected ${coordinateSize * 2}-byte IEEE P1363 signature, got ${p1363.size}."
        }
        val r = toDerUnsignedInteger(p1363.copyOfRange(0, coordinateSize))
        val s = toDerUnsignedInteger(p1363.copyOfRange(coordinateSize, coordinateSize * 2))
        val bodyLen = r.size + s.size
        val out = ByteArrayOutputStream(2 + bodyLen)
        out.write(0x30)
        writeDerLength(out, bodyLen)
        out.write(r)
        out.write(s)
        return out.toByteArray()
    }

    private data class DerLength(val length: Int, val nextOffset: Int)

    private fun readDerLength(data: ByteArray, offset: Int): DerLength {
        if (offset >= data.size) throw IllegalArgumentException("Truncated DER length.")
        val first = data[offset].toInt() and 0xFF
        if (first and 0x80 == 0) {
            return DerLength(first, offset + 1)
        }
        val byteCount = first and 0x7F
        if (byteCount == 0 || byteCount > 4 || offset + 1 + byteCount > data.size) {
            throw IllegalArgumentException("Unsupported DER length encoding.")
        }
        var len = 0
        for (i in 0 until byteCount) {
            len = (len shl 8) or (data[offset + 1 + i].toInt() and 0xFF)
        }
        return DerLength(len, offset + 1 + byteCount)
    }

    private fun writeDerLength(out: ByteArrayOutputStream, length: Int) {
        if (length < 0x80) {
            out.write(length)
        } else {
            out.write(0x81)
            out.write(length)
        }
    }

    private fun copyUnsignedFixed(src: ByteArray, dst: ByteArray, dstOffset: Int, width: Int) {
        var start = 0
        while (start < src.size - 1 && src[start].toInt() == 0) {
            start++
        }
        val effectiveLen = src.size - start
        if (effectiveLen > width) {
            throw IllegalArgumentException("ECDSA coordinate exceeds $width bytes.")
        }
        val pad = width - effectiveLen
        System.arraycopy(src, start, dst, dstOffset + pad, effectiveLen)
    }

    private fun toDerUnsignedInteger(raw: ByteArray): ByteArray {
        var start = 0
        while (start < raw.size - 1 && raw[start].toInt() == 0) {
            start++
        }
        val needsSignZero = (raw[start].toInt() and 0x80) != 0
        val bodyLen = (raw.size - start) + if (needsSignZero) 1 else 0
        val out = ByteArrayOutputStream(2 + bodyLen)
        out.write(0x02)
        writeDerLength(out, bodyLen)
        if (needsSignZero) {
            out.write(0)
        }
        out.write(raw, start, raw.size - start)
        return out.toByteArray()
    }
}

/**
 * Hardware/OS-backed ECDSA P-256 keypair inside Android Keystore.
 * Private keys never leave the Keystore and are never written to disk in plaintext.
 */
class AndroidKeyStoreDeviceKeyProvider(
    private val alias: String = DEFAULT_ALIAS,
) : DeviceKeyProvider {
    private val keyStore: KeyStore
        get() = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }

    override fun ensureKeyPair(): DevicePublicKeyInfo {
        val existing = getPublicKeyInfo()
        if (existing != null) return existing

        val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_SIGN,
        )
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .build()
        generator.initialize(spec)
        val pair = generator.generateKeyPair()
        val spki = pair.public.encoded
        return DevicePublicKeyInfo(
            spkiBase64 = Base64Codec.encode(spki),
            spkiSha256Fingerprint = TlsPinValidator.sha256Hex(spki),
        )
    }

    override fun getPublicKeyInfo(): DevicePublicKeyInfo? {
        val ks = keyStore
        val cert = ks.getCertificate(alias) ?: return null
        val spki = cert.publicKey.encoded
        return DevicePublicKeyInfo(
            spkiBase64 = Base64Codec.encode(spki),
            spkiSha256Fingerprint = TlsPinValidator.sha256Hex(spki),
        )
    }

    override fun signCanonicalPayload(canonicalBytes: ByteArray): ByteArray {
        ensureKeyPair()
        val ks = keyStore
        val privateKey = ks.getKey(alias, null) as? PrivateKey
            ?: throw IllegalStateException("Device signing key is unavailable in Android Keystore.")
        val signer = Signature.getInstance("SHA256withECDSA")
        signer.initSign(privateKey)
        signer.update(canonicalBytes)
        return EcdsaSignatureFormat.derToIeeeP1363(signer.sign())
    }

    override fun deleteKeyPair() {
        val ks = keyStore
        if (ks.containsAlias(alias)) {
            ks.deleteEntry(alias)
        }
    }

    companion object {
        const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        const val DEFAULT_ALIAS = "pqcontrol_bridge_device_p256"
    }
}

/**
 * In-memory JCA ECDSA P-256 key provider for deterministic JVM unit tests.
 */
class InMemoryEcdsaKeyProvider : DeviceKeyProvider {
    private var keyPair: java.security.KeyPair? = null

    override fun ensureKeyPair(): DevicePublicKeyInfo {
        val current = keyPair ?: run {
            val generator = KeyPairGenerator.getInstance("EC")
            generator.initialize(ECGenParameterSpec("secp256r1"))
            generator.generateKeyPair().also { keyPair = it }
        }
        val spki = current.public.encoded
        return DevicePublicKeyInfo(
            spkiBase64 = Base64Codec.encode(spki),
            spkiSha256Fingerprint = TlsPinValidator.sha256Hex(spki),
        )
    }

    override fun getPublicKeyInfo(): DevicePublicKeyInfo? {
        val spki = keyPair?.public?.encoded ?: return null
        return DevicePublicKeyInfo(
            spkiBase64 = Base64Codec.encode(spki),
            spkiSha256Fingerprint = TlsPinValidator.sha256Hex(spki),
        )
    }

    override fun signCanonicalPayload(canonicalBytes: ByteArray): ByteArray {
        val current = keyPair ?: run {
            ensureKeyPair()
            keyPair!!
        }
        val signer = Signature.getInstance("SHA256withECDSA")
        signer.initSign(current.private)
        signer.update(canonicalBytes)
        return EcdsaSignatureFormat.derToIeeeP1363(signer.sign())
    }

    override fun deleteKeyPair() {
        keyPair = null
    }
}

/**
 * Uses a pre-provisioned ECDSA P-256 keypair baked into a private sideloaded APK
 * so the owner's single phone connects immediately without pairing codes or QR flows.
 */
class PreprovisionedEcdsaKeyProvider(
    private val pkcs8Base64: String,
    private val spkiBase64: String,
) : DeviceKeyProvider {
    private val spkiBytes: ByteArray by lazy { Base64Codec.decode(spkiBase64) }
    private val spkiSha256: String by lazy { TlsPinValidator.sha256Hex(spkiBytes) }
    private val privateKey: PrivateKey by lazy {
        val spec = PKCS8EncodedKeySpec(Base64Codec.decode(pkcs8Base64))
        KeyFactory.getInstance("EC").generatePrivate(spec)
    }

    override fun ensureKeyPair(): DevicePublicKeyInfo =
        DevicePublicKeyInfo(spkiBase64 = spkiBase64, spkiSha256Fingerprint = spkiSha256)

    override fun getPublicKeyInfo(): DevicePublicKeyInfo = ensureKeyPair()

    override fun signCanonicalPayload(canonicalBytes: ByteArray): ByteArray {
        val signer = Signature.getInstance("SHA256withECDSA")
        signer.initSign(privateKey)
        signer.update(canonicalBytes)
        return EcdsaSignatureFormat.derToIeeeP1363(signer.sign())
    }

    override fun deleteKeyPair() = Unit
}
