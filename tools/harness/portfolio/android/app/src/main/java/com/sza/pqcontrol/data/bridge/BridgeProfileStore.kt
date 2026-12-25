package com.sza.pqcontrol.data.bridge

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.BridgeProfile
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

interface BridgeByteCipher {
    fun encrypt(plaintext: ByteArray): ByteArray
    fun decrypt(ciphertext: ByteArray): ByteArray
}

/**
 * Encrypts the persisted bridge profile at rest using an AES-256-GCM key held in Android Keystore.
 * Envelope layout: [magic "PQK1" (4 bytes)][ivLen (1 byte)][iv][ciphertext + GCM tag].
 */
class AndroidKeyStoreAesGcmCipher(
    private val alias: String = DEFAULT_ALIAS,
) : BridgeByteCipher {
    override fun encrypt(plaintext: ByteArray): ByteArray {
        val key = getOrCreateKey()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = cipher.iv
        val body = cipher.doFinal(plaintext)
        val out = ByteArray(MAGIC.size + 1 + iv.size + body.size)
        System.arraycopy(MAGIC, 0, out, 0, MAGIC.size)
        out[MAGIC.size] = iv.size.toByte()
        System.arraycopy(iv, 0, out, MAGIC.size + 1, iv.size)
        System.arraycopy(body, 0, out, MAGIC.size + 1 + iv.size, body.size)
        return out
    }

    override fun decrypt(ciphertext: ByteArray): ByteArray {
        if (ciphertext.size < MAGIC.size + 2) {
            throw IOException("Encrypted bridge profile envelope is truncated.")
        }
        for (i in MAGIC.indices) {
            if (ciphertext[i] != MAGIC[i]) {
                throw IOException("Encrypted bridge profile header is invalid.")
            }
        }
        val ivLen = ciphertext[MAGIC.size].toInt() and 0xFF
        val bodyOffset = MAGIC.size + 1 + ivLen
        if (ivLen == 0 || bodyOffset >= ciphertext.size) {
            throw IOException("Encrypted bridge profile IV length is invalid.")
        }
        val iv = ciphertext.copyOfRange(MAGIC.size + 1, bodyOffset)
        val body = ciphertext.copyOfRange(bodyOffset, ciphertext.size)
        val key = getOrCreateKey()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
        return cipher.doFinal(body)
    }

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        val existing = ks.getKey(alias, null) as? SecretKey
        if (existing != null) return existing
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    companion object {
        const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        const val DEFAULT_ALIAS = "pqcontrol_bridge_profile_aes256"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
        private val MAGIC = byteArrayOf('P'.code.toByte(), 'Q'.code.toByte(), 'K'.code.toByte(), '1'.code.toByte())
    }
}

interface BridgeProfileStore {
    val profile: StateFlow<BridgeProfile?>
    suspend fun load(): BridgeProfile?
    suspend fun save(profile: BridgeProfile)
    suspend fun updateLastStreamSeq(seq: Long)
    suspend fun markRevoked(reason: String)
    suspend fun clear()
}

/**
 * Persists the enrolled bridge profile encrypted at rest (never plaintext JSON, never pairing codes).
 */
class EncryptedFileBridgeProfileStore(
    private val file: File,
    private val cipher: BridgeByteCipher,
) : BridgeProfileStore {
    private val mutex = Mutex()
    private val _profile = MutableStateFlow<BridgeProfile?>(null)
    override val profile: StateFlow<BridgeProfile?> = _profile.asStateFlow()

    override suspend fun load(): BridgeProfile? = mutex.withLock {
        if (!file.exists()) {
            _profile.value = null
            return@withLock null
        }
        val decoded = runCatching {
            val raw = file.readBytes()
            val plain = cipher.decrypt(raw)
            AtomicJsonFileSupport.json.decodeFromString(
                BridgeProfile.serializer(),
                String(plain, Charsets.UTF_8),
            )
        }.getOrNull()
        _profile.value = decoded
        decoded
    }

    override suspend fun save(profile: BridgeProfile) = mutex.withLock {
        persistLocked(profile)
    }

    override suspend fun updateLastStreamSeq(seq: Long) = mutex.withLock {
        val current = _profile.value ?: return@withLock
        if (seq <= current.lastStreamSeq) return@withLock
        persistLocked(current.copy(lastStreamSeq = seq))
    }

    override suspend fun markRevoked(reason: String) = mutex.withLock {
        val current = _profile.value ?: return@withLock
        persistLocked(current.copy(revoked = true, revokedReason = reason))
    }

    override suspend fun clear() = mutex.withLock {
        if (file.exists()) {
            file.delete()
        }
        _profile.value = null
    }

    private fun persistLocked(profile: BridgeProfile) {
        val json = AtomicJsonFileSupport.json.encodeToString(BridgeProfile.serializer(), profile)
        val encrypted = cipher.encrypt(json.toByteArray(Charsets.UTF_8))
        val parent = file.parentFile
        if (parent != null && !parent.exists() && !parent.mkdirs()) {
            throw IOException("Failed to create profile directory: ${parent.absolutePath}")
        }
        val tempFile = File(parent, "${file.name}.tmp")
        FileOutputStream(tempFile).use { out ->
            out.write(encrypted)
            out.flush()
            out.fd.sync()
        }
        if (!tempFile.renameTo(file)) {
            if (file.exists() && !file.delete()) {
                throw IOException("Failed to replace encrypted bridge profile: ${file.absolutePath}")
            }
            if (!tempFile.renameTo(file)) {
                throw IOException("Failed to move encrypted bridge profile into place: ${file.absolutePath}")
            }
        }
        _profile.value = profile
    }
}
