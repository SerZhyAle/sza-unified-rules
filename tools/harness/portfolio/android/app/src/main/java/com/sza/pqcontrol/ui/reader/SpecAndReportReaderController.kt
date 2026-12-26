package com.sza.pqcontrol.ui.reader

import com.sza.pqcontrol.reader.ImageZoomMath
import com.sza.pqcontrol.reader.ImageZoomState
import com.sza.pqcontrol.reader.MarkdownSpecParser
import com.sza.pqcontrol.reader.MobileReportDocument
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.reader.NoOpVoicePlaybackEngine
import com.sza.pqcontrol.reader.ParsedMarkdownSpec
import com.sza.pqcontrol.reader.ParsedMobileReport
import com.sza.pqcontrol.reader.ReportBadgeTone
import com.sza.pqcontrol.reader.ReportSectionParser
import com.sza.pqcontrol.reader.TicketAttachmentBinary
import com.sza.pqcontrol.reader.TicketAttachmentDescriptor
import com.sza.pqcontrol.reader.TicketAttachmentKind
import com.sza.pqcontrol.reader.TicketPassTimelineEntry
import com.sza.pqcontrol.reader.TicketReaderDocument
import com.sza.pqcontrol.reader.VoiceAttachmentPlayerController
import com.sza.pqcontrol.reader.VoiceClipPlaybackState
import com.sza.pqcontrol.reader.VoicePlaybackEngine
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageFetchResult
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.Locale

sealed interface ImageLightboxState {
    data object Hidden : ImageLightboxState

    data class Loading(val descriptor: TicketAttachmentDescriptor) : ImageLightboxState

    data class Ready(
        val descriptor: TicketAttachmentDescriptor,
        val binary: TicketAttachmentBinary,
        val zoom: ImageZoomState = ImageZoomState(),
    ) : ImageLightboxState

    data class UnavailableOffline(
        val descriptor: TicketAttachmentDescriptor,
        val reason: String,
    ) : ImageLightboxState

    data class Error(
        val descriptor: TicketAttachmentDescriptor,
        val reason: String,
    ) : ImageLightboxState
}

object PassTimelineFormatter {
    fun formatDurationSeconds(seconds: Double): String {
        if (!seconds.isFinite() || seconds <= 0.0) return "0 с"
        val total = seconds.toLong()
        val minutes = total / 60L
        val remSeconds = total % 60L
        return if (minutes >= 60L) {
            val hours = minutes / 60L
            val remMinutes = minutes % 60L
            "${hours} ч ${remMinutes} мин"
        } else if (minutes > 0L) {
            "${minutes} мин ${remSeconds} с"
        } else if (seconds < 10.0 && seconds != total.toDouble()) {
            String.format(Locale.US, "%.1f с", seconds)
        } else {
            "${total} с"
        }
    }

    fun classifyOutcomeTone(entry: TicketPassTimelineEntry): ReportBadgeTone {
        val norm = entry.outcome.trim().lowercase(Locale.US)
        return when {
            entry.failed || norm.contains("fail") || norm.contains("error") || norm.contains("broken") -> ReportBadgeTone.DANGER
            norm.contains("yield") || norm.contains("warn") || norm.contains("partial") || norm.contains("limit") || norm.contains("stall") -> ReportBadgeTone.WARNING
            entry.advanced || norm.contains("pass") || norm.contains("done") || norm.contains("ok") || norm.contains("implemented") || norm.contains("verified") -> ReportBadgeTone.SUCCESS
            else -> ReportBadgeTone.INFO
        }
    }

    fun formatTransition(entry: TicketPassTimelineEntry): String {
        val before = entry.statusBefore.trim()
        val after = entry.statusAfter.trim()
        return when {
            before.isNotEmpty() && after.isNotEmpty() && before != after -> "$before -> $after"
            after.isNotEmpty() -> after
            before.isNotEmpty() -> before
            else -> ""
        }
    }

    fun formatAgentModel(entry: TicketPassTimelineEntry): String {
        val provider = entry.provider.trim()
        val model = entry.model.trim()
        return when {
            provider.isNotEmpty() && model.isNotEmpty() -> "$provider / $model"
            model.isNotEmpty() -> model
            provider.isNotEmpty() -> provider
            else -> "агент"
        }
    }
}

data class SpecReaderUiState(
    val project: String = "",
    val ticketId: String = "",
    val document: TicketReaderDocument? = null,
    val parsedSpec: ParsedMarkdownSpec? = null,
    val imageAttachments: List<TicketAttachmentDescriptor> = emptyList(),
    val voiceAttachments: List<TicketAttachmentDescriptor> = emptyList(),
    val otherAttachments: List<TicketAttachmentDescriptor> = emptyList(),
    val lightbox: ImageLightboxState = ImageLightboxState.Hidden,
    val isOnline: Boolean = true,
    val isLoading: Boolean = false,
    val isFromCache: Boolean = false,
    val offlineNotice: String? = null,
    val errorMessage: String? = null,
) {
    val ticketRef: String
        get() = when {
            project.isNotBlank() && ticketId.isNotBlank() -> "$project:$ticketId"
            document != null -> document.ticketRef
            else -> ticketId
        }
}

/**
 * Strictly read-only controller for the mobile Markdown spec reader, pinch-zoom image lightbox,
 * playable voice attachment strip, and pass-history timeline.
 */
class SpecReaderController(
    private val repository: TriageBridgeRepository,
    voiceEngine: VoicePlaybackEngine = NoOpVoicePlaybackEngine,
    initialOnline: Boolean = true,
) {
    private val voicePlayer = VoiceAttachmentPlayerController(voiceEngine)
    private val imageMemoryCache = linkedMapOf<String, TicketAttachmentBinary>()

    private val _state = MutableStateFlow(SpecReaderUiState(isOnline = initialOnline))
    val state: StateFlow<SpecReaderUiState> = _state.asStateFlow()

    val voicePlaybackState: StateFlow<VoiceClipPlaybackState>
        get() = voicePlayer.state

    fun setOnlineState(isOnline: Boolean) {
        val current = _state.value
        _state.value = current.copy(
            isOnline = isOnline,
            offlineNotice = if (isOnline && !current.isFromCache) null else current.offlineNotice,
        )
    }

    suspend fun openTicket(
        project: String,
        id: String,
        maxPasses: Int? = null,
    ) {
        val cleanProject = project.trim()
        val cleanId = id.trim()
        if (cleanProject != _state.value.project || cleanId != _state.value.ticketId) {
            voicePlayer.stopAndRelease()
            imageMemoryCache.clear()
        }
        _state.value = _state.value.copy(
            project = cleanProject,
            ticketId = cleanId,
            isLoading = true,
            errorMessage = null,
            lightbox = ImageLightboxState.Hidden,
        )

        when (val result = repository.fetchTicketReader(cleanProject, cleanId, maxPasses)) {
            is TriageFetchResult.Live -> applyDocument(result.data, isFromCache = false, offlineNotice = null)
            is TriageFetchResult.CachedOffline -> applyDocument(
                result.data,
                isFromCache = true,
                offlineNotice = result.reason.ifBlank { "Офлайн - показана кэшированная спецификация только для чтения." },
            )

            is TriageFetchResult.Unavailable -> {
                _state.value = _state.value.copy(
                    isLoading = false,
                    errorMessage = result.reason.ifBlank { "Спецификация недоступна." },
                )
            }
        }
    }

    suspend fun openImageLightbox(descriptor: TicketAttachmentDescriptor) {
        val current = _state.value
        val cached = imageMemoryCache[descriptor.name]
        if (cached != null) {
            _state.value = current.copy(
                lightbox = ImageLightboxState.Ready(
                    descriptor = descriptor,
                    binary = cached,
                    zoom = ImageZoomMath.reset(),
                ),
            )
            return
        }

        if (!current.isOnline || !descriptor.canFetch) {
            _state.value = current.copy(
                lightbox = ImageLightboxState.UnavailableOffline(
                    descriptor = descriptor,
                    reason = IMAGE_UNAVAILABLE_OFFLINE,
                ),
            )
            return
        }

        _state.value = current.copy(lightbox = ImageLightboxState.Loading(descriptor))
        val doc = current.document
        val project = doc?.project?.ifBlank { current.project } ?: current.project
        val id = doc?.id?.ifBlank { current.ticketId } ?: current.ticketId

        when (val fetched = repository.fetchTicketAttachment(project, id, descriptor.name)) {
            is TriageFetchResult.Live -> {
                imageMemoryCache[descriptor.name] = fetched.data
                _state.value = _state.value.copy(
                    lightbox = ImageLightboxState.Ready(
                        descriptor = descriptor,
                        binary = fetched.data,
                        zoom = ImageZoomMath.reset(),
                    ),
                )
            }

            is TriageFetchResult.CachedOffline -> {
                imageMemoryCache[descriptor.name] = fetched.data
                _state.value = _state.value.copy(
                    lightbox = ImageLightboxState.Ready(
                        descriptor = descriptor,
                        binary = fetched.data,
                        zoom = ImageZoomMath.reset(),
                    ),
                )
            }

            is TriageFetchResult.Unavailable -> {
                val lightbox = if (!_state.value.isOnline) {
                    ImageLightboxState.UnavailableOffline(
                        descriptor = descriptor,
                        reason = fetched.reason.ifBlank { IMAGE_UNAVAILABLE_OFFLINE },
                    )
                } else {
                    ImageLightboxState.Error(
                        descriptor = descriptor,
                        reason = fetched.reason.ifBlank { "Не удалось загрузить вложенное изображение." },
                    )
                }
                _state.value = _state.value.copy(lightbox = lightbox)
            }
        }
    }

    fun updateImageTransform(
        zoomFactor: Float,
        panDeltaX: Float,
        panDeltaY: Float,
        viewportWidthPx: Float,
        viewportHeightPx: Float,
    ) {
        val ready = _state.value.lightbox as? ImageLightboxState.Ready ?: return
        val nextZoom = ImageZoomMath.applyTransform(
            current = ready.zoom,
            zoomFactor = zoomFactor,
            panDeltaX = panDeltaX,
            panDeltaY = panDeltaY,
            viewportWidthPx = viewportWidthPx,
            viewportHeightPx = viewportHeightPx,
        )
        _state.value = _state.value.copy(lightbox = ready.copy(zoom = nextZoom))
    }

    fun doubleTapImageZoom() {
        val ready = _state.value.lightbox as? ImageLightboxState.Ready ?: return
        _state.value = _state.value.copy(lightbox = ready.copy(zoom = ImageZoomMath.toggleDoubleTap(ready.zoom)))
    }

    fun resetImageZoom() {
        val ready = _state.value.lightbox as? ImageLightboxState.Ready ?: return
        _state.value = _state.value.copy(lightbox = ready.copy(zoom = ImageZoomMath.reset()))
    }

    fun closeImageLightbox() {
        _state.value = _state.value.copy(lightbox = ImageLightboxState.Hidden)
    }

    suspend fun toggleVoiceClip(descriptor: TicketAttachmentDescriptor) {
        val current = _state.value
        val doc = current.document
        val project = doc?.project?.ifBlank { current.project } ?: current.project
        val id = doc?.id?.ifBlank { current.ticketId } ?: current.ticketId
        voicePlayer.togglePlayPause(
            descriptor = descriptor,
            isOnline = current.isOnline,
        ) { clipName ->
            repository.fetchTicketAttachment(project, id, clipName)
        }
    }

    fun seekVoiceToFraction(fraction: Float) {
        voicePlayer.seekToFraction(fraction)
    }

    fun pollVoiceProgress() {
        voicePlayer.pollProgress()
    }

    fun releaseMedia() {
        voicePlayer.stopAndRelease()
    }

    private fun applyDocument(
        doc: TicketReaderDocument,
        isFromCache: Boolean,
        offlineNotice: String?,
    ) {
        val parsed = MarkdownSpecParser.parse(
            markdown = doc.content,
            fallbackTitle = doc.title,
            fallbackStatus = doc.status,
            isTruncated = doc.truncated,
        )
        val images = mutableListOf<TicketAttachmentDescriptor>()
        val voices = mutableListOf<TicketAttachmentDescriptor>()
        val others = mutableListOf<TicketAttachmentDescriptor>()
        for (item in doc.attachments) {
            when (item.attachmentKind) {
                TicketAttachmentKind.IMAGE -> images.add(item)
                TicketAttachmentKind.VOICE,
                TicketAttachmentKind.AUDIO,
                -> voices.add(item)

                TicketAttachmentKind.LOG,
                TicketAttachmentKind.OTHER,
                -> others.add(item)
            }
        }
        _state.value = _state.value.copy(
            project = doc.project.ifBlank { _state.value.project },
            ticketId = doc.id.ifBlank { _state.value.ticketId },
            document = doc,
            parsedSpec = parsed,
            imageAttachments = images,
            voiceAttachments = voices,
            otherAttachments = others,
            isLoading = false,
            isFromCache = isFromCache,
            offlineNotice = offlineNotice,
            errorMessage = null,
        )
    }

    companion object {
        const val IMAGE_UNAVAILABLE_OFFLINE = "Скриншот недоступен офлайн. Подключитесь к сети для просмотра."
    }
}

data class MobileReportReaderUiState(
    val selectedKind: MobileReportKind = MobileReportKind.DAILY_WATCH,
    val parsedByKind: Map<MobileReportKind, ParsedMobileReport> = emptyMap(),
    val documentsByKind: Map<MobileReportKind, MobileReportDocument> = emptyMap(),
    val isFromCacheByKind: Map<MobileReportKind, Boolean> = emptyMap(),
    val isLoading: Boolean = false,
    val isOnline: Boolean = true,
    val offlineNotice: String? = null,
    val errorMessage: String? = null,
) {
    val currentParsedReport: ParsedMobileReport?
        get() = parsedByKind[selectedKind]

    val isCurrentFromCache: Boolean
        get() = isFromCacheByKind[selectedKind] == true
}

/**
 * Strictly read-only controller for Daily Watch alerts, Nightly failure lists,
 * and Release summaries.
 */
class MobileReportReaderController(
    private val repository: TriageBridgeRepository,
    initialOnline: Boolean = true,
) {
    private val _state = MutableStateFlow(MobileReportReaderUiState(isOnline = initialOnline))
    val state: StateFlow<MobileReportReaderUiState> = _state.asStateFlow()

    fun setOnlineState(isOnline: Boolean) {
        val current = _state.value
        _state.value = current.copy(
            isOnline = isOnline,
            offlineNotice = if (isOnline && !current.isCurrentFromCache) null else current.offlineNotice,
        )
    }

    suspend fun selectKind(
        kind: MobileReportKind,
        forceRefresh: Boolean = false,
    ) {
        val existing = _state.value.parsedByKind[kind]
        _state.value = _state.value.copy(selectedKind = kind, errorMessage = null)
        if (existing != null && !forceRefresh) {
            return
        }
        loadKind(kind)
    }

    suspend fun refreshCurrent() {
        loadKind(_state.value.selectedKind)
    }

    private suspend fun loadKind(kind: MobileReportKind) {
        _state.value = _state.value.copy(isLoading = true, errorMessage = null)
        when (val result = repository.fetchReport(kind)) {
            is TriageFetchResult.Live -> {
                val parsed = ReportSectionParser.parse(result.data)
                val current = _state.value
                _state.value = current.copy(
                    parsedByKind = current.parsedByKind + (kind to parsed),
                    documentsByKind = current.documentsByKind + (kind to result.data),
                    isFromCacheByKind = current.isFromCacheByKind + (kind to false),
                    isLoading = false,
                    offlineNotice = null,
                    errorMessage = null,
                )
            }

            is TriageFetchResult.CachedOffline -> {
                val parsed = ReportSectionParser.parse(result.data)
                val current = _state.value
                _state.value = current.copy(
                    parsedByKind = current.parsedByKind + (kind to parsed),
                    documentsByKind = current.documentsByKind + (kind to result.data),
                    isFromCacheByKind = current.isFromCacheByKind + (kind to true),
                    isLoading = false,
                    offlineNotice = result.reason.ifBlank { "Офлайн - показан кэшированный отчёт только для чтения." },
                    errorMessage = null,
                )
            }

            is TriageFetchResult.Unavailable -> {
                _state.value = _state.value.copy(
                    isLoading = false,
                    errorMessage = result.reason.ifBlank { "Отчёт недоступен." },
                )
            }
        }
    }
}
