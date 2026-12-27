package com.sza.pqcontrol.domain.workers

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.DoubleConfirmationProof
import java.util.UUID

fun interface WorkerBridgeCommandDispatcher {
    suspend fun send(
        verb: String,
        args: Map<String, String>,
        doubleConfirmation: DoubleConfirmationProof?,
    ): BridgeCommandOutcome
}

enum class WorkerSteeringFeedbackTone {
    SUCCESS,
    WARNING,
    ERROR,
    INFO,
}

data class WorkerSteeringFeedback(
    val slotId: String,
    val actionLabel: String,
    val tone: WorkerSteeringFeedbackTone,
    val message: String,
    val isGrantDenied: Boolean = false,
    val isOffline: Boolean = false,
    val isAuthRejected: Boolean = false,
)

sealed interface ForceKillStep {
    data object Idle : ForceKillStep

    data class AwaitingFirstConfirm(
        val slotId: String,
        val projectKey: String,
        val ticketId: String,
    ) : ForceKillStep

    data class AwaitingSecondConfirm(
        val slotId: String,
        val projectKey: String,
        val ticketId: String,
        val firstId: String,
        val firstAtEpochMs: Long,
    ) : ForceKillStep
}

/**
 * Matches CANONR-0943 RemotePermissionEvaluator.cs double-confirmation rules byte for byte.
 */
object ForceKillGuard {
    const val CONFIRMATION_MIN_GAP_MS = 1_000L
    const val CONFIRMATION_MAX_GAP_MS = 120_000L
    const val CONFIRMATION_MAX_AGE_MS = 300_000L

    const val VERB_FORCE_KILL = "worker kill"
    const val VERB_STOP_AFTER_PASS = "queue pause"

    fun remainingCooldownMs(firstAtEpochMs: Long, nowEpochMs: Long): Long {
        val elapsed = (nowEpochMs - firstAtEpochMs).coerceAtLeast(0L)
        return (CONFIRMATION_MIN_GAP_MS - elapsed).coerceAtLeast(0L)
    }

    fun validateProof(
        targetWorkerId: String,
        proof: DoubleConfirmationProof?,
        issuedAtEpochMs: Long,
    ): String? {
        if (proof == null) return "double-confirmation-required"
        if (proof.firstId.isBlank() || proof.secondId.isBlank()) return "double-confirmation-incomplete"
        if (proof.firstId == proof.secondId) return "double-confirmation-not-distinct"
        val gapMs = proof.secondAtEpochMs - proof.firstAtEpochMs
        if (gapMs < CONFIRMATION_MIN_GAP_MS) return "double-confirmation-too-close"
        if (gapMs > CONFIRMATION_MAX_GAP_MS) return "double-confirmation-too-far-apart"
        if (proof.secondAtEpochMs > issuedAtEpochMs) return "double-confirmation-after-request"
        if (issuedAtEpochMs - proof.firstAtEpochMs > CONFIRMATION_MAX_AGE_MS) return "double-confirmation-stale"
        if (proof.targetWorkerId.isBlank()) return "double-confirmation-incomplete"
        if (proof.targetWorkerId != targetWorkerId.trim()) return "double-confirmation-wrong-worker"
        return null
    }

    fun buildProofFromStep(
        step: ForceKillStep.AwaitingSecondConfirm,
        nowEpochMs: Long,
        secondId: String,
    ): Pair<DoubleConfirmationProof?, String?> {
        val candidate = DoubleConfirmationProof(
            firstId = step.firstId,
            firstAtEpochMs = step.firstAtEpochMs,
            secondId = secondId,
            secondAtEpochMs = nowEpochMs,
            targetWorkerId = step.slotId.trim(),
        )
        val error = validateProof(step.slotId, candidate, nowEpochMs)
        return if (error == null) candidate to null else null to error
    }
}

class WorkerSteeringController(
    private val dispatcher: WorkerBridgeCommandDispatcher,
    private val appText: AppText,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val idFactory: () -> String = { UUID.randomUUID().toString() },
) {
    fun beginFirstConfirmation(step: ForceKillStep.AwaitingFirstConfirm): ForceKillStep.AwaitingSecondConfirm {
        return ForceKillStep.AwaitingSecondConfirm(
            slotId = step.slotId.trim(),
            projectKey = step.projectKey.trim(),
            ticketId = step.ticketId.trim(),
            firstId = idFactory(),
            firstAtEpochMs = clockMs(),
        )
    }

    suspend fun stopAfterPass(
        slotId: String,
        isOnline: Boolean,
    ): WorkerSteeringFeedback {
        val cleanSlot = slotId.trim()
        if (!isOnline) {
            return WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_stop_after_pass),
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = appText.get(R.string.worker_stop_offline_slot, cleanSlot),
                isOffline = true,
            )
        }
        val args = mapOf(
            "worker" to cleanSlot,
            "mode" to "after-pass",
        )
        return when (val outcome = dispatcher.send(ForceKillGuard.VERB_STOP_AFTER_PASS, args, null)) {
            is BridgeCommandOutcome.Done -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_stop_after_pass),
                tone = WorkerSteeringFeedbackTone.SUCCESS,
                message = appText.get(R.string.worker_stop_requested, cleanSlot),
            )

            is BridgeCommandOutcome.MissingGrant -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_stop_after_pass),
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = appText.get(R.string.grant_missing_everyday, outcome.verb),
                isGrantDenied = true,
            )

            is BridgeCommandOutcome.AuthRejected -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_stop_after_pass),
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = outcome.reason,
                isAuthRejected = true,
            )

            is BridgeCommandOutcome.Offline -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_stop_after_pass),
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = outcome.detail ?: appText.get(R.string.worker_stop_unavailable),
                isOffline = true,
            )

            is BridgeCommandOutcome.BridgeError -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_stop_after_pass),
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = appText.get(R.string.worker_stop_failed, cleanSlot, outcome.reason),
            )
        }
    }

    suspend fun forceKill(
        slotId: String,
        proof: DoubleConfirmationProof?,
        isOnline: Boolean,
    ): WorkerSteeringFeedback {
        val cleanSlot = slotId.trim()
        if (!isOnline) {
            return WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = appText.get(R.string.worker_kill_offline),
                isOffline = true,
            )
        }
        val proofError = ForceKillGuard.validateProof(cleanSlot, proof, clockMs())
        if (proofError != null || proof == null) {
            return WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = appText.get(R.string.worker_kill_blocked, proofError.toString(), cleanSlot),
            )
        }

        val args = mapOf(
            "worker" to cleanSlot,
            "confirm-first" to proof.firstId,
            "confirm-second" to proof.secondId,
        )
        return when (val outcome = dispatcher.send(ForceKillGuard.VERB_FORCE_KILL, args, proof)) {
            is BridgeCommandOutcome.Done -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.SUCCESS,
                message = appText.get(R.string.worker_kill_sent, cleanSlot),
            )

            is BridgeCommandOutcome.MissingGrant -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = appText.get(R.string.grant_missing_high_risk, outcome.verb),
                isGrantDenied = true,
            )

            is BridgeCommandOutcome.AuthRejected -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = outcome.reason,
                isAuthRejected = true,
            )

            is BridgeCommandOutcome.Offline -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.WARNING,
                message = outcome.detail ?: appText.get(R.string.worker_kill_offline),
                isOffline = true,
            )

            is BridgeCommandOutcome.BridgeError -> WorkerSteeringFeedback(
                slotId = cleanSlot,
                actionLabel = appText.get(R.string.worker_action_force_kill),
                tone = WorkerSteeringFeedbackTone.ERROR,
                message = appText.get(R.string.worker_kill_rejected, cleanSlot, outcome.reason),
            )
        }
    }
}
