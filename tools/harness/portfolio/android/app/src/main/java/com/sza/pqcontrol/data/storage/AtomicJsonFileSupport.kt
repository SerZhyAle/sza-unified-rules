package com.sza.pqcontrol.data.storage

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.Json
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.MessageDigest

object AtomicJsonFileSupport {
    @OptIn(ExperimentalSerializationApi::class)
    val json: Json = Json {
        encodeDefaults = true
        ignoreUnknownKeys = true
        prettyPrint = true
        prettyPrintIndent = "  "
        explicitNulls = false
    }

    /**
     * Writes UTF-8 (no BOM, LF line endings) to a sibling temp file, fsyncs, and replaces targetFile.
     * Avoids java.nio.file so API 24-25 stay compatible without additional desugaring.
     */
    fun writeUtf8Atomic(targetFile: File, content: String) {
        val parent = targetFile.parentFile
        if (parent != null && !parent.exists() && !parent.mkdirs()) {
            throw IOException("Failed to create directory: ${parent.absolutePath}")
        }
        val normalized = content.replace("\r\n", "\n").replace("\r", "\n")
        val bytes = normalized.toByteArray(Charsets.UTF_8)
        val tempFile = File(parent, "${targetFile.name}.tmp")
        FileOutputStream(tempFile).use { stream ->
            stream.write(bytes)
            stream.flush()
            stream.fd.sync()
        }
        if (tempFile.renameTo(targetFile)) {
            return
        }
        // Fallback when replacing an existing file on filesystems where renameTo does not overwrite.
        if (targetFile.exists() && !targetFile.delete()) {
            throw IOException("Failed to replace existing file: ${targetFile.absolutePath}")
        }
        if (!tempFile.renameTo(targetFile)) {
            throw IOException("Failed to move temp file into place: ${targetFile.absolutePath}")
        }
    }

    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val chars = CharArray(digest.size * 2)
        val hex = "0123456789abcdef"
        for (i in digest.indices) {
            val value = digest[i].toInt() and 0xFF
            chars[i * 2] = hex[value ushr 4]
            chars[i * 2 + 1] = hex[value and 0x0F]
        }
        return String(chars)
    }
}
