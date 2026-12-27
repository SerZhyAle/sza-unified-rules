package com.sza.pqcontrol.share

import android.content.ContentResolver
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.OpenableColumns
import androidx.core.content.IntentCompat
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.triage.TriageDecisionPolicy
import java.io.ByteArrayOutputStream

/**
 * Android framework adapter for reading `ACTION_SEND` / `ACTION_SEND_MULTIPLE` intents and
 * system Photo Picker (`ActivityResultContracts.PickVisualMedia`) URIs safely without adding
 * broad storage permissions to `AndroidManifest.xml`.
 */
object AndroidShareIntentExtractor {
    fun isShareIntent(intent: Intent?): Boolean {
        val action = intent?.action ?: return false
        return action == Intent.ACTION_SEND || action == Intent.ACTION_SEND_MULTIPLE
    }

    fun extract(
        intent: Intent,
        contentResolver: ContentResolver,
        appText: AppText,
    ): RawShareIntentData {
        val action = intent.action
        val mimeType = intent.type
        val sharedText = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        val sharedSubject = intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT)?.toString()

        val uris = linkedSetOf<Uri>()
        when (action) {
            Intent.ACTION_SEND -> {
                IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let {
                    uris.add(it)
                }
            }

            Intent.ACTION_SEND_MULTIPLE -> {
                IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
                    ?.filterNotNull()
                    ?.forEach { uris.add(it) }
            }
        }

        if (uris.isEmpty()) {
            val clipData = intent.clipData
            if (clipData != null) {
                for (i in 0 until clipData.itemCount) {
                    val uri = clipData.getItemAt(i)?.uri
                    if (uri != null) uris.add(uri)
                }
            }
        }

        val sources = uris.map { uri ->
            val displayName = queryDisplayName(contentResolver, uri)
            val declaredMime = runCatching { contentResolver.getType(uri) }.getOrNull()
            SharedStreamSource(
                sourceUri = uri.toString(),
                suggestedName = displayName,
                declaredMimeType = declaredMime,
                readBytes = { maxBytes -> readBoundedStream(contentResolver, uri, maxBytes, appText) },
            )
        }

        return RawShareIntentData(
            action = action,
            mimeType = mimeType,
            sharedText = sharedText,
            sharedSubject = sharedSubject,
            streamSources = sources,
        )
    }

    fun readPickedPhoto(
        uri: Uri,
        contentResolver: ContentResolver,
        appText: AppText,
        maxRawBytes: Long = ShareIntentConstants.MAX_SHARED_IMAGE_BYTES,
    ): Pair<String?, SharedStreamReadResult> {
        val displayName = queryDisplayName(contentResolver, uri)
        val result = readBoundedStream(contentResolver, uri, maxRawBytes, appText)
        return displayName to result
    }

    /**
     * Downscales and JPEG-compresses oversized phone screenshots to fit within the
     * Remote Bridge `device-test decide` payload ceiling (45 KB).
     */
    fun compressImageToLimit(
        sourceBytes: ByteArray,
        maxBytes: Int = TriageDecisionPolicy.MAX_SCREENSHOT_BYTES,
    ): ByteArray? {
        if (sourceBytes.isEmpty()) return null
        if (sourceBytes.size <= maxBytes &&
            TriageDecisionPolicy.detectSupportedImageExtension(sourceBytes) != null
        ) {
            return sourceBytes
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(sourceBytes, 0, sourceBytes.size, bounds)
        val origWidth = bounds.outWidth
        val origHeight = bounds.outHeight
        if (origWidth <= 0 || origHeight <= 0) return null

        val sampleSizes = listOf(1, 2, 4, 6, 8, 12)
        val qualities = listOf(80, 68, 56, 44, 34, 24)
        for (sample in sampleSizes) {
            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.RGB_565
            }
            val bitmap = BitmapFactory.decodeByteArray(sourceBytes, 0, sourceBytes.size, decodeOpts)
                ?: continue
            try {
                for (quality in qualities) {
                    val out = ByteArrayOutputStream()
                    val encoded = bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
                    if (!encoded) continue
                    val bytes = out.toByteArray()
                    if (bytes.isNotEmpty() && bytes.size <= maxBytes) {
                        return bytes
                    }
                }
            } finally {
                bitmap.recycle()
            }
        }
        return null
    }

    private fun readBoundedStream(
        contentResolver: ContentResolver,
        uri: Uri,
        maxBytes: Long,
        appText: AppText,
    ): SharedStreamReadResult {
        return try {
            val input = contentResolver.openInputStream(uri)
                ?: return SharedStreamReadResult.Unreadable(appText.get(R.string.share_file_open_failed))
            input.use { stream ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(16 * 1024)
                var total = 0L
                while (true) {
                    val read = stream.read(buffer)
                    if (read < 0) break
                    total += read.toLong()
                    if (total > maxBytes) {
                        return SharedStreamReadResult.TooLarge(maxBytes)
                    }
                    out.write(buffer, 0, read)
                }
                SharedStreamReadResult.Ok(out.toByteArray())
            }
        } catch (e: SecurityException) {
            SharedStreamReadResult.Unreadable(appText.get(R.string.share_file_access_denied))
        } catch (e: Exception) {
            SharedStreamReadResult.Unreadable(e.message ?: appText.get(R.string.share_file_read_failed))
        }
    }

    private fun queryDisplayName(contentResolver: ContentResolver, uri: Uri): String? {
        return runCatching {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) cursor.getString(index) else null
                } else {
                    null
                }
            }
        }.getOrNull() ?: uri.lastPathSegment
    }
}
