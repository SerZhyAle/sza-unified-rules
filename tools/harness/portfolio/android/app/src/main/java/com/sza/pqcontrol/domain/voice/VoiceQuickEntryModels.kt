package com.sza.pqcontrol.domain.voice

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.text.AppText
import kotlin.math.ceil

enum class VoiceEntrySource(
    val wireValue: String,
    @StringRes val labelRes: Int,
) {
    IN_APP("in_app", R.string.voice_source_in_app),
    WIDGET("widget", R.string.voice_source_widget),
    SHORTCUT("shortcut", R.string.voice_source_shortcut),
    QUICK_SETTINGS_TILE("tile", R.string.voice_source_tile);

    companion object {
        fun fromWireValue(raw: String?): VoiceEntrySource {
            val normalized = raw?.trim()?.lowercase().orEmpty()
            return entries.firstOrNull { it.wireValue == normalized } ?: IN_APP
        }
    }
}

data class VoiceEntryLaunchRequest(
    val source: VoiceEntrySource,
    val autoStartRecording: Boolean,
    val useInstantSendUndoWindow: Boolean,
    val preselectedProject: String?,
)

sealed interface VoiceDeliveryTapTarget {
    data class OpenTicket(
        val projectKey: String?,
        val ticketId: String,
        val packetId: String,
    ) : VoiceDeliveryTapTarget

    data class OpenDeliveryStatusList(
        val packetId: String,
    ) : VoiceDeliveryTapTarget
}

object VoiceEntryIntentContract {
    const val ACTION_QUICK_VOICE_CAPTURE = "com.sza.pqcontrol.action.QUICK_VOICE_CAPTURE"
    const val ACTION_OPEN_VOICE_DELIVERY = "com.sza.pqcontrol.action.OPEN_VOICE_DELIVERY"
    const val SHORTCUT_ID_DICTATE_TASK = "dictate_task"

    const val EXTRA_ENTRY_SOURCE = "pq_voice_entry_source"
    const val EXTRA_AUTO_START = "pq_voice_auto_start"
    const val EXTRA_INSTANT_SEND = "pq_voice_instant_send"
    const val EXTRA_PROJECT_KEY = "pq_voice_project_key"
    const val EXTRA_DELIVERY_TARGET = "pq_voice_delivery_target"
    const val EXTRA_TICKET_ID = "pq_voice_ticket_id"
    const val EXTRA_PACKET_ID = "pq_voice_packet_id"

    const val TARGET_TICKET = "ticket"
    const val TARGET_DELIVERY_STATUS = "delivery_status"

    fun buildQuickCaptureExtras(
        source: VoiceEntrySource,
        autoStart: Boolean = true,
        instantSend: Boolean = true,
        projectKey: String? = null,
    ): Map<String, String> = buildMap {
        put(EXTRA_ENTRY_SOURCE, source.wireValue)
        put(EXTRA_AUTO_START, autoStart.toString())
        put(EXTRA_INSTANT_SEND, instantSend.toString())
        projectKey?.trim()?.takeIf { it.isNotEmpty() }?.let { put(EXTRA_PROJECT_KEY, it) }
    }

    fun parseQuickCaptureLaunch(
        action: String?,
        extras: Map<String, String?>,
    ): VoiceEntryLaunchRequest? {
        if (action != ACTION_QUICK_VOICE_CAPTURE) return null
        val source = VoiceEntrySource.fromWireValue(extras[EXTRA_ENTRY_SOURCE])
        val autoStart = extras[EXTRA_AUTO_START]?.trim()?.lowercase()?.let {
            it != "false" && it != "0"
        } ?: true
        val instantSend = extras[EXTRA_INSTANT_SEND]?.trim()?.lowercase()?.let {
            it != "false" && it != "0"
        } ?: (source != VoiceEntrySource.IN_APP)
        val projectKey = extras[EXTRA_PROJECT_KEY]?.trim()?.takeIf { it.isNotEmpty() }
        return VoiceEntryLaunchRequest(
            source = source,
            autoStartRecording = autoStart,
            useInstantSendUndoWindow = instantSend,
            preselectedProject = projectKey,
        )
    }

    fun buildDeliveryExtras(target: VoiceDeliveryTapTarget): Map<String, String> = buildMap {
        when (target) {
            is VoiceDeliveryTapTarget.OpenTicket -> {
                put(EXTRA_DELIVERY_TARGET, TARGET_TICKET)
                put(EXTRA_TICKET_ID, target.ticketId)
                put(EXTRA_PACKET_ID, target.packetId)
                target.projectKey?.trim()?.takeIf { it.isNotEmpty() }?.let {
                    put(EXTRA_PROJECT_KEY, it)
                }
            }

            is VoiceDeliveryTapTarget.OpenDeliveryStatusList -> {
                put(EXTRA_DELIVERY_TARGET, TARGET_DELIVERY_STATUS)
                put(EXTRA_PACKET_ID, target.packetId)
            }
        }
    }

    fun parseDeliveryTapTarget(
        action: String?,
        extras: Map<String, String?>,
    ): VoiceDeliveryTapTarget? {
        if (action != ACTION_OPEN_VOICE_DELIVERY) return null
        val targetKind = extras[EXTRA_DELIVERY_TARGET]?.trim()?.lowercase() ?: return null
        val packetId = extras[EXTRA_PACKET_ID]?.trim().orEmpty()
        return when (targetKind) {
            TARGET_TICKET -> {
                val ticketId = extras[EXTRA_TICKET_ID]?.trim().orEmpty()
                if (ticketId.isEmpty()) {
                    VoiceDeliveryTapTarget.OpenDeliveryStatusList(packetId = packetId)
                } else {
                    VoiceDeliveryTapTarget.OpenTicket(
                        projectKey = extras[EXTRA_PROJECT_KEY]?.trim()?.takeIf { it.isNotEmpty() },
                        ticketId = ticketId,
                        packetId = packetId,
                    )
                }
            }

            TARGET_DELIVERY_STATUS -> VoiceDeliveryTapTarget.OpenDeliveryStatusList(packetId = packetId)
            else -> null
        }
    }
}

object VoiceUndoWindowConfig {
    const val DEFAULT_SECONDS = 5
    const val MIN_SECONDS = 0
    const val MAX_SECONDS = 15
    val PRESET_OPTIONS_SECONDS: List<Int> = listOf(0, 3, 5, 8, 10)

    fun clampSeconds(raw: Int): Int = raw.coerceIn(MIN_SECONDS, MAX_SECONDS)
}

sealed interface VoiceUndoWindowState {
    data object Idle : VoiceUndoWindowState

    data class CountingDown(
        val totalSeconds: Int,
        val remainingSeconds: Int,
        val remainingMs: Long,
        val startedAtEpochMs: Long,
        val deadlineEpochMs: Long,
        val previewText: String,
        val isVoiceOnly: Boolean,
        val suggestedProjectKey: String?,
        val taskType: VoiceTaskType,
        val entrySource: VoiceEntrySource,
    ) : VoiceUndoWindowState {
        val progressFraction: Float
            get() {
                val totalMs = (totalSeconds * 1000L).coerceAtLeast(1L)
                return (remainingMs.toFloat() / totalMs.toFloat()).coerceIn(0f, 1f)
            }
    }

    data class CancelledByUndo(
        val entrySource: VoiceEntrySource,
        val cancelledAtEpochMs: Long,
    ) : VoiceUndoWindowState

    data class PausedForEdit(
        val entrySource: VoiceEntrySource,
        val pausedAtEpochMs: Long,
    ) : VoiceUndoWindowState

    data class ReadyToSend(
        val entrySource: VoiceEntrySource,
        val triggeredImmediately: Boolean,
    ) : VoiceUndoWindowState
}

object VoiceUndoWindowMachine {
    fun start(
        durationSeconds: Int,
        nowEpochMs: Long,
        previewText: String,
        isVoiceOnly: Boolean,
        suggestedProjectKey: String?,
        taskType: VoiceTaskType,
        entrySource: VoiceEntrySource,
    ): VoiceUndoWindowState {
        val clamped = VoiceUndoWindowConfig.clampSeconds(durationSeconds)
        if (clamped <= 0) {
            return VoiceUndoWindowState.PausedForEdit(
                entrySource = entrySource,
                pausedAtEpochMs = nowEpochMs,
            )
        }
        val totalMs = clamped * 1000L
        return VoiceUndoWindowState.CountingDown(
            totalSeconds = clamped,
            remainingSeconds = clamped,
            remainingMs = totalMs,
            startedAtEpochMs = nowEpochMs,
            deadlineEpochMs = nowEpochMs + totalMs,
            previewText = previewText,
            isVoiceOnly = isVoiceOnly,
            suggestedProjectKey = suggestedProjectKey,
            taskType = taskType,
            entrySource = entrySource,
        )
    }

    fun tick(
        state: VoiceUndoWindowState,
        nowEpochMs: Long,
    ): VoiceUndoWindowState {
        val current = state as? VoiceUndoWindowState.CountingDown ?: return state
        val remainingMs = (current.deadlineEpochMs - nowEpochMs).coerceAtLeast(0L)
        if (remainingMs <= 0L) {
            return VoiceUndoWindowState.ReadyToSend(
                entrySource = current.entrySource,
                triggeredImmediately = false,
            )
        }
        val remainingSeconds = ceil(remainingMs.toDouble() / 1000.0).toInt().coerceIn(1, current.totalSeconds)
        return current.copy(
            remainingMs = remainingMs,
            remainingSeconds = remainingSeconds,
        )
    }

    fun undo(
        state: VoiceUndoWindowState,
        nowEpochMs: Long,
    ): VoiceUndoWindowState {
        val current = state as? VoiceUndoWindowState.CountingDown ?: return state
        return VoiceUndoWindowState.CancelledByUndo(
            entrySource = current.entrySource,
            cancelledAtEpochMs = nowEpochMs,
        )
    }

    fun edit(
        state: VoiceUndoWindowState,
        nowEpochMs: Long,
    ): VoiceUndoWindowState {
        val current = state as? VoiceUndoWindowState.CountingDown ?: return state
        return VoiceUndoWindowState.PausedForEdit(
            entrySource = current.entrySource,
            pausedAtEpochMs = nowEpochMs,
        )
    }

    fun sendNow(state: VoiceUndoWindowState): VoiceUndoWindowState {
        val current = state as? VoiceUndoWindowState.CountingDown ?: return state
        return VoiceUndoWindowState.ReadyToSend(
            entrySource = current.entrySource,
            triggeredImmediately = true,
        )
    }
}

data class VoiceDeliveryConfirmation(
    val packetId: String,
    val state: CaptureDeliveryState,
    val headline: String,
    val detail: String,
    val actionLabel: String,
    val isOnlineSuccess: Boolean,
    val tapTarget: VoiceDeliveryTapTarget,
    val createdAtEpochMs: Long,
)

object VoiceDeliveryConfirmationPresenter {
    fun formatQualifiedTicketRef(
        projectKey: String?,
        rawTicketId: String,
    ): String {
        val cleanedId = rawTicketId.trim()
        if (cleanedId.contains(':')) return cleanedId
        val cleanedProject = projectKey?.trim()?.takeIf { it.isNotEmpty() }
        return if (cleanedProject != null) "$cleanedProject:$cleanedId" else cleanedId
    }

    fun extractProjectAndTicket(
        projectKey: String?,
        rawTicketId: String,
    ): Pair<String?, String> {
        val cleanedId = rawTicketId.trim()
        if (cleanedId.contains(':')) {
            val parts = cleanedId.split(':', limit = 2)
            val parsedProject = parts[0].trim().takeIf { it.isNotEmpty() } ?: projectKey?.trim()?.takeIf { it.isNotEmpty() }
            val parsedTicket = parts[1].trim().ifEmpty { cleanedId }
            return parsedProject to parsedTicket
        }
        return projectKey?.trim()?.takeIf { it.isNotEmpty() } to cleanedId
    }

    fun fromOutcome(
        outcome: VoiceSubmissionOutcome,
        projectKey: String?,
        createdAtEpochMs: Long,
        appText: AppText,
    ): VoiceDeliveryConfirmation {
        val firstRawTicket = outcome.assignedTicketIds.firstOrNull { it.isNotBlank() }
        if ((outcome.state == CaptureDeliveryState.FILED || outcome.state == CaptureDeliveryState.RUNNING) &&
            firstRawTicket != null
        ) {
            val qualified = formatQualifiedTicketRef(projectKey, firstRawTicket)
            val (resolvedProject, resolvedTicket) = extractProjectAndTicket(projectKey, firstRawTicket)
            val headline = if (outcome.state == CaptureDeliveryState.RUNNING) {
                appText.get(R.string.voice_confirm_created_running, qualified)
            } else {
                appText.get(R.string.voice_ticket_created, qualified)
            }
            return VoiceDeliveryConfirmation(
                packetId = outcome.packetId,
                state = outcome.state,
                headline = headline,
                detail = appText.get(R.string.voice_confirm_open_detail, qualified),
                actionLabel = appText.get(R.string.voice_confirm_open_action),
                isOnlineSuccess = true,
                tapTarget = VoiceDeliveryTapTarget.OpenTicket(
                    projectKey = resolvedProject,
                    ticketId = resolvedTicket,
                    packetId = outcome.packetId,
                ),
                createdAtEpochMs = createdAtEpochMs,
            )
        }

        if (outcome.state == CaptureDeliveryState.SENT) {
            return VoiceDeliveryConfirmation(
                packetId = outcome.packetId,
                state = outcome.state,
                headline = appText.get(R.string.voice_sent_waiting_id),
                detail = appText.get(R.string.voice_confirm_track_detail),
                actionLabel = appText.get(R.string.voice_confirm_status_action),
                isOnlineSuccess = true,
                tapTarget = VoiceDeliveryTapTarget.OpenDeliveryStatusList(packetId = outcome.packetId),
                createdAtEpochMs = createdAtEpochMs,
            )
        }

        val detail = if (outcome.exportedToDriveSpool) {
            appText.get(R.string.voice_confirm_spooled_detail)
        } else {
            appText.get(R.string.voice_confirm_saved_detail)
        }
        return VoiceDeliveryConfirmation(
            packetId = outcome.packetId,
            state = outcome.state,
            headline = appText.get(R.string.voice_confirm_offline_headline),
            detail = detail,
            actionLabel = appText.get(R.string.voice_confirm_delivery_action),
            isOnlineSuccess = false,
            tapTarget = VoiceDeliveryTapTarget.OpenDeliveryStatusList(packetId = outcome.packetId),
            createdAtEpochMs = createdAtEpochMs,
        )
    }
}
