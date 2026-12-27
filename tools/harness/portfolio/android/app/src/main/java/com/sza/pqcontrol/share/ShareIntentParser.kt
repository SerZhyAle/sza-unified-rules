package com.sza.pqcontrol.share

import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.model.InboxPacketManifest
import com.sza.pqcontrol.domain.model.InboxPacketValidator
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.triage.TriageDecisionPolicy
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.UUID

/**
 * Pure Kotlin share-intent parser, safe internal copier, and screenshot validator.
 * Contains zero Android framework imports so it runs cleanly in fast JVM unit tests.
 */
object ShareIntentParser {
    private val INVALID_FILE_CHARS = Regex("[^A-Za-z0-9._-]")
    private val PROJECT_KEY_REGEX = Regex("^[a-z][a-z0-9-]*$")

    fun parseAndCopy(
        raw: RawShareIntentData,
        destinationDir: File,
        appText: AppText,
        clockMs: () -> Long = { System.currentTimeMillis() },
        shareIdProvider: () -> String = { "shr-${clockMs()}-${UUID.randomUUID().toString().take(8)}" },
    ): ShareParseResult {
        val action = raw.action?.trim().orEmpty()
        if (action != ShareIntentConstants.ACTION_SEND &&
            action != ShareIntentConstants.ACTION_SEND_MULTIPLE
        ) {
            return ShareParseResult.Ignored
        }

        val mime = raw.mimeType?.trim()?.lowercase().orEmpty()
        val isTextMime = mime.startsWith("text/") || mime == ShareIntentConstants.MIME_TEXT_PLAIN
        val isImageMime = mime.startsWith("image/")
        val hasStreams = raw.streamSources.isNotEmpty()
        val cleanText = raw.sharedText?.trim()?.takeIf { it.isNotEmpty() }
        val cleanSubject = raw.sharedSubject?.trim()?.takeIf { it.isNotEmpty() }

        if (!isTextMime && !isImageMime && !hasStreams && cleanText == null && cleanSubject == null) {
            return ShareParseResult.Rejected(appText.get(R.string.share_unsupported_data))
        }

        if (mime.isNotEmpty() && !isTextMime && !isImageMime && mime != "*/*") {
            return ShareParseResult.Rejected(appText.get(R.string.share_unsupported_mime))
        }

        val nowMs = clockMs()
        val shareId = shareIdProvider().replace(INVALID_FILE_CHARS, "-").take(48).ifBlank { "shr-$nowMs" }
        val warnings = mutableListOf<String>()
        val copiedImages = mutableListOf<CopiedSharedImage>()
        val usedFileNames = mutableSetOf<String>()
        var cumulativeBytes = 0L

        val sources = if (raw.streamSources.size > ShareIntentConstants.MAX_SHARED_IMAGES) {
            warnings.add(appText.get(R.string.share_only_first_images, ShareIntentConstants.MAX_SHARED_IMAGES))
            raw.streamSources.take(ShareIntentConstants.MAX_SHARED_IMAGES)
        } else {
            raw.streamSources
        }

        val shareDir = File(destinationDir, shareId)
        for ((index, source) in sources.withIndex()) {
            when (val readResult = source.readBytes(ShareIntentConstants.MAX_SHARED_IMAGE_BYTES)) {
                is SharedStreamReadResult.TooLarge -> {
                    warnings.add(appText.get(R.string.share_skip_over_limit, index + 1, formatMegabytes(readResult.limitBytes, appText)))
                }

                is SharedStreamReadResult.Unreadable -> {
                    warnings.add(appText.get(R.string.share_skip_reason, index + 1, readResult.reason))
                }

                is SharedStreamReadResult.Ok -> {
                    val bytes = readResult.bytes
                    if (bytes.isEmpty()) {
                        warnings.add(appText.get(R.string.share_skip_empty, index + 1))
                        continue
                    }
                    if (bytes.size.toLong() > ShareIntentConstants.MAX_SHARED_IMAGE_BYTES) {
                        warnings.add(
                            appText.get(R.string.share_skip_over_limit, index + 1, formatMegabytes(ShareIntentConstants.MAX_SHARED_IMAGE_BYTES, appText)),
                        )
                        continue
                    }
                    if (cumulativeBytes + bytes.size.toLong() > InboxPacketManifest.MAX_PACKET_BYTES) {
                        warnings.add(appText.get(R.string.share_skip_packet_full, index + 1))
                        continue
                    }

                    val ext = TriageDecisionPolicy.detectSupportedImageExtension(bytes)
                    if (ext == null) {
                        warnings.add(appText.get(R.string.share_skip_format, index + 1))
                        continue
                    }

                    val safeName = resolveUniqueSafeImageName(
                        suggestedName = source.suggestedName,
                        detectedExt = ext,
                        index = index + 1,
                        timestampMs = nowMs,
                        usedNames = usedFileNames,
                    )

                    val copied = copyImageAtomically(
                        shareDir = shareDir,
                        fileName = safeName,
                        bytes = bytes,
                        mimeType = mimeTypeForExtension(ext),
                    )
                    if (copied == null) {
                        warnings.add(appText.get(R.string.share_skip_copy_failed, index + 1))
                        continue
                    }

                    usedFileNames.add(safeName.lowercase())
                    cumulativeBytes += copied.sizeBytes
                    copiedImages.add(copied)
                }
            }
        }

        val payload = IncomingSharePayload(
            shareId = shareId,
            createdAtEpochMs = nowMs,
            sharedText = cleanText,
            sharedSubject = cleanSubject,
            copiedImages = copiedImages,
            warnings = warnings,
        )

        if (!payload.hasContent) {
            cleanupShareDirectory(payload)
            val reason = warnings.firstOrNull()
                ?: appText.get(R.string.share_no_content)
            return ShareParseResult.Rejected(reason = reason, warnings = warnings)
        }

        return ShareParseResult.Ready(payload)
    }

    fun prepareDeviceTestScreenshot(
        bytes: ByteArray,
        fileName: String?,
        appText: AppText,
        maxBytes: Int = TriageDecisionPolicy.MAX_SCREENSHOT_BYTES,
        compressor: ((sourceBytes: ByteArray, maxBytes: Int) -> ByteArray?)? = null,
    ): ScreenshotPreparationResult {
        if (bytes.isEmpty()) {
            return ScreenshotPreparationResult.Rejected(appText.get(R.string.share_image_empty))
        }
        val initialExt = TriageDecisionPolicy.detectSupportedImageExtension(bytes)
            ?: return ScreenshotPreparationResult.Rejected(
                appText.get(R.string.share_screenshot_invalid),
            )

        val candidateBytes: ByteArray
        val finalExt: String
        if (bytes.size > maxBytes) {
            val compressed = compressor?.invoke(bytes, maxBytes)
            if (compressed == null || compressed.isEmpty() || compressed.size > maxBytes) {
                return ScreenshotPreparationResult.Rejected(
                    appText.get(R.string.share_screenshot_too_large, formatKilobytes(bytes.size.toLong(), appText), formatKilobytes(maxBytes.toLong(), appText)),
                )
            }
            val compressedExt = TriageDecisionPolicy.detectSupportedImageExtension(compressed)
                ?: return ScreenshotPreparationResult.Rejected(
                    appText.get(R.string.share_screenshot_compressed_invalid),
                )
            candidateBytes = compressed
            finalExt = compressedExt
        } else {
            candidateBytes = bytes
            finalExt = initialExt
        }

        val safeName = resolveUniqueSafeImageName(
            suggestedName = fileName,
            detectedExt = finalExt,
            index = 1,
            timestampMs = System.currentTimeMillis(),
            usedNames = emptySet(),
        )

        return ScreenshotPreparationResult.Ready(
            fileName = safeName,
            bytes = candidateBytes,
            mimeType = mimeTypeForExtension(finalExt),
            sha256 = AtomicJsonFileSupport.sha256Hex(candidateBytes),
        )
    }

    fun resolveUniqueSafeImageName(
        suggestedName: String?,
        detectedExt: String,
        index: Int,
        timestampMs: Long,
        usedNames: Set<String>,
    ): String {
        val rawLeaf = suggestedName
            ?.trim()
            ?.substringAfterLast('/')
            ?.substringAfterLast('\\')
            .orEmpty()
        val sanitizedRaw = rawLeaf
            .replace("..", "")
            .replace(':', '_')
            .replace(INVALID_FILE_CHARS, "_")
            .trim('_', '.')

        val stemRaw = if (sanitizedRaw.isNotEmpty() && !sanitizedRaw.equals("manifest.json", ignoreCase = true)) {
            val dotIdx = sanitizedRaw.lastIndexOf('.')
            val rawStem = if (dotIdx > 0) sanitizedRaw.substring(0, dotIdx) else sanitizedRaw
            rawStem.replace('.', '_').trim('_').take(48)
        } else {
            ""
        }

        val baseStem = stemRaw.ifBlank { "shared-$timestampMs-$index" }
        var candidate = "$baseStem$detectedExt"
        if (!isCompletelySafeName(candidate)) {
            candidate = "shared-$timestampMs-$index$detectedExt"
        }

        var suffix = 2
        while (candidate.lowercase() in usedNames) {
            candidate = "${baseStem.take(40)}-$suffix$detectedExt"
            suffix++
        }
        return candidate
    }

    fun isValidOptionalProjectKey(raw: String?): Boolean {
        val clean = raw?.trim()?.lowercase().orEmpty()
        return clean.isEmpty() || PROJECT_KEY_REGEX.matches(clean)
    }

    fun mimeTypeForExtension(ext: String): String = when (ext.lowercase()) {
        ".png" -> "image/png"
        ".jpg", ".jpeg" -> "image/jpeg"
        ".webp" -> "image/webp"
        else -> "application/octet-stream"
    }

    fun cleanupShareDirectory(payload: IncomingSharePayload?) {
        val firstPath = payload?.copiedImages?.firstOrNull()?.localFilePath ?: return
        runCatching {
            val parent = File(firstPath).parentFile ?: return@runCatching
            if (parent.exists() && parent.isDirectory) {
                parent.listFiles()?.forEach { child ->
                    if (child.isFile) child.delete()
                }
                parent.delete()
            }
        }
    }

    private fun copyImageAtomically(
        shareDir: File,
        fileName: String,
        bytes: ByteArray,
        mimeType: String,
    ): CopiedSharedImage? {
        return runCatching {
            if (!shareDir.exists() && !shareDir.mkdirs()) {
                throw IOException("Failed to create share directory: ${shareDir.absolutePath}")
            }
            val target = File(shareDir, fileName)
            val temp = File(shareDir, "${fileName}.tmp")
            FileOutputStream(temp).use { stream ->
                stream.write(bytes)
                stream.flush()
                stream.fd.sync()
            }
            if (!temp.renameTo(target)) {
                if (target.exists() && !target.delete()) {
                    throw IOException("Failed to replace existing shared file.")
                }
                if (!temp.renameTo(target)) {
                    throw IOException("Failed to move shared image into place.")
                }
            }
            CopiedSharedImage(
                fileName = fileName,
                localFilePath = target.absolutePath,
                mimeType = mimeType,
                sizeBytes = bytes.size.toLong(),
                sha256 = AtomicJsonFileSupport.sha256Hex(bytes),
            )
        }.getOrNull()
    }

    private fun isCompletelySafeName(name: String): Boolean {
        return TriageDecisionPolicy.isSafeSingleFileName(name) &&
            InboxPacketValidator.isSafeFileName(name)
    }

    private fun formatKilobytes(bytes: Long, appText: AppText): String {
        val kb = (bytes + 1023L) / 1024L
        return appText.get(R.string.share_size_kb, kb)
    }

    private fun formatMegabytes(bytes: Long, appText: AppText): String {
        val mb = (bytes + (1024L * 1024L - 1L)) / (1024L * 1024L)
        return appText.get(R.string.share_size_mb, mb)
    }
}
