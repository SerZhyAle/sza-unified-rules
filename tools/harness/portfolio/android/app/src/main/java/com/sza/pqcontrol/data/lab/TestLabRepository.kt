package com.sza.pqcontrol.data.lab

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.lab.LabAccessGateResolver
import com.sza.pqcontrol.domain.lab.LabGrantRefusalInfo
import com.sza.pqcontrol.domain.lab.LabGrantTier
import com.sza.pqcontrol.domain.lab.LabHoldAck
import com.sza.pqcontrol.domain.lab.LabPowerState
import com.sza.pqcontrol.domain.lab.LabSnapshot
import com.sza.pqcontrol.domain.lab.LabTargetItem
import com.sza.pqcontrol.domain.lab.LabTargetValidator
import com.sza.pqcontrol.domain.lab.StagePowerAck
import com.sza.pqcontrol.domain.lab.StageScreenshotCapture
import com.sza.pqcontrol.domain.lab.TestLabOpResult
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.time.Instant

/**
 * Repository consuming CANONR-1065's direct TLS Remote Bridge lab verbs:
 * - lab list (strictly passive: never wakes sleeping stages)
 * - lab hold (Owner Hold toggle, Everyday Control grant)
 * - stage wake / stage sleep (High-Risk Control grant)
 * - screenshot capture (strictly on-demand single frame; never streams video and never wakes sleeping stages)
 *
 * Personal devices are never wiped, reset, signed out, or uninstalled.
 */
class TestLabRepository(
    private val transport: TestLabTransport,
    private val appText: AppText,
    private val clockUtc: () -> String = { Instant.now().toString() },
) {
    private val _snapshot = MutableStateFlow(LabSnapshot())
    val snapshot: StateFlow<LabSnapshot> = _snapshot.asStateFlow()

    private val _highRiskGrantStatus = MutableStateFlow(HighRiskGrantStatus.UNKNOWN)
    val highRiskGrantStatus: StateFlow<HighRiskGrantStatus> = _highRiskGrantStatus.asStateFlow()

    private val _everydayGrantStatus = MutableStateFlow(HighRiskGrantStatus.UNKNOWN)
    val everydayGrantStatus: StateFlow<HighRiskGrantStatus> = _everydayGrantStatus.asStateFlow()

    private val _lastGrantRefusal = MutableStateFlow<LabGrantRefusalInfo?>(null)
    val lastGrantRefusal: StateFlow<LabGrantRefusalInfo?> = _lastGrantRefusal.asStateFlow()

    suspend fun refreshLab(
        kind: String? = null,
        projectKey: String? = null,
    ): TestLabOpResult<LabSnapshot> {
        val args = buildMap {
            kind?.trim()?.takeIf { it.isNotEmpty() }?.let { put("kind", it) }
            projectKey?.trim()?.takeIf { it.isNotEmpty() }?.let { put("project", it) }
        }
        return when (val outcome = transport.sendCommand(VERB_LAB_LIST, args)) {
            is BridgeCommandOutcome.Done -> {
                val raw = outcome.dataJson
                if (raw.isNullOrBlank()) {
                    return TestLabOpResult.Failed("failed", 1, appText.get(R.string.lab_msg_empty_snapshot))
                }
                val parsed = TestLabWireParser.parseLabList(raw, appText)
                    ?: return TestLabOpResult.Failed("failed", 1, appText.get(R.string.lab_msg_bad_list))
                val stamped = if (parsed.capturedAtUtc.isBlank()) {
                    parsed.copy(capturedAtUtc = clockUtc())
                } else {
                    parsed
                }
                _snapshot.value = stamped
                TestLabOpResult.Success(stamped, outcome.requestId)
            }

            else -> mapError(VERB_LAB_LIST, LabGrantTier.READ_ONLY, outcome)
        }
    }

    suspend fun setOwnerHold(
        targetId: String,
        holdOn: Boolean,
        note: String = "",
    ): TestLabOpResult<LabHoldAck> {
        val cleanTarget = targetId.trim()
        LabTargetValidator.validateTarget(cleanTarget, appText)?.let { error ->
            return TestLabOpResult.InvalidInput(error)
        }
        val cleanNote = note.trim()
        val args = buildMap {
            put("target", cleanTarget)
            put("state", if (holdOn) "on" else "off")
            if (cleanNote.isNotEmpty()) put("note", cleanNote)
        }
        return when (val outcome = transport.sendCommand(VERB_LAB_HOLD, args)) {
            is BridgeCommandOutcome.Done -> {
                _everydayGrantStatus.value = HighRiskGrantStatus.GRANTED
                if (_lastGrantRefusal.value?.requiredTier == LabGrantTier.EVERYDAY) {
                    _lastGrantRefusal.value = null
                }
                val ack = TestLabWireParser.parseLabHoldAck(outcome.dataJson, cleanTarget, holdOn, cleanNote, appText)
                updateTargetInSnapshot(ack.targetId) { current ->
                    current.copy(
                        isOwnerHeld = ack.isOwnerHeld,
                        ownerHoldNote = if (ack.isOwnerHeld) ack.note else "",
                        state = when {
                            ack.isOwnerHeld && current.state == LabPowerState.UNKNOWN -> LabPowerState.OWNER_HELD
                            !ack.isOwnerHeld && current.state == LabPowerState.OWNER_HELD -> LabPowerState.UNKNOWN
                            else -> current.state
                        },
                        lease = when {
                            ack.isOwnerHeld -> (current.lease ?: com.sza.pqcontrol.domain.lab.LabTargetLease()).copy(
                                isOwnerHold = true,
                                reason = ack.note.ifBlank { current.lease?.reason.orEmpty() },
                            )
                            current.lease?.isOwnerHold == true -> null
                            else -> current.lease
                        },
                    )
                }
                TestLabOpResult.Success(ack, outcome.requestId)
            }

            else -> mapError(VERB_LAB_HOLD, LabGrantTier.EVERYDAY, outcome)
        }
    }

    suspend fun wakeStage(stageName: String): TestLabOpResult<StagePowerAck> {
        val cleanStage = stageName.trim()
        LabTargetValidator.validateTarget(cleanStage, appText)?.let { error ->
            return TestLabOpResult.InvalidInput(error)
        }
        val args = mapOf("stage" to cleanStage)
        return when (val outcome = transport.sendCommand(VERB_STAGE_WAKE, args)) {
            is BridgeCommandOutcome.Done -> {
                markHighRiskGranted()
                val ack = TestLabWireParser.parseStagePowerAck(outcome.dataJson, cleanStage, isWake = true, appText = appText)
                if (!ack.skippedOwnerHold) {
                    updateTargetInSnapshot(cleanStage) { it.copy(state = ack.resultingState) }
                }
                TestLabOpResult.Success(ack, outcome.requestId)
            }

            else -> mapError(VERB_STAGE_WAKE, LabGrantTier.HIGH_RISK, outcome)
        }
    }

    suspend fun sleepStage(stageName: String): TestLabOpResult<StagePowerAck> {
        val cleanStage = stageName.trim()
        LabTargetValidator.validateTarget(cleanStage, appText)?.let { error ->
            return TestLabOpResult.InvalidInput(error)
        }
        val args = mapOf("stage" to cleanStage)
        return when (val outcome = transport.sendCommand(VERB_STAGE_SLEEP, args)) {
            is BridgeCommandOutcome.Done -> {
                markHighRiskGranted()
                val ack = TestLabWireParser.parseStagePowerAck(outcome.dataJson, cleanStage, isWake = false, appText = appText)
                if (!ack.skippedOwnerHold) {
                    updateTargetInSnapshot(cleanStage) { it.copy(state = LabPowerState.SLEEPING) }
                }
                TestLabOpResult.Success(ack, outcome.requestId)
            }

            else -> mapError(VERB_STAGE_SLEEP, LabGrantTier.HIGH_RISK, outcome)
        }
    }

    suspend fun captureScreenshot(target: LabTargetItem): TestLabOpResult<StageScreenshotCapture> {
        val cleanTarget = target.targetId.trim()
        LabTargetValidator.validateTarget(cleanTarget, appText)?.let { error ->
            return TestLabOpResult.InvalidInput(error)
        }
        if (!target.supportsScreenshot) {
            return TestLabOpResult.InvalidInput(appText.get(R.string.lab_msg_no_screenshot, target.displayName))
        }
        // Strictly non-waking: never send stage wake or capture against a sleeping VM.
        if (target.state.isSleeping) {
            return TestLabOpResult.Failed(
                outcome = "refused",
                exitCode = 16,
                reason = appText.get(R.string.lab_msg_wake_first, target.displayName),
            )
        }
        if (target.state.isOfflineOrUnreachable) {
            return TestLabOpResult.Failed(
                outcome = "busy",
                exitCode = 11,
                reason = appText.get(R.string.lab_msg_target_offline, target.displayName),
            )
        }

        val args = mapOf("target" to cleanTarget)
        return when (val outcome = transport.sendCommand(VERB_SCREENSHOT_CAPTURE, args)) {
            is BridgeCommandOutcome.Done -> {
                val raw = outcome.dataJson
                if (raw.isNullOrBlank()) {
                    return TestLabOpResult.Failed("failed", 1, appText.get(R.string.lab_msg_empty_screenshot_reply))
                }
                when (
                    val parsed = TestLabWireParser.parseScreenshotPayload(
                        rawJson = raw,
                        targetId = cleanTarget,
                        targetName = target.displayName,
                        fallbackUtc = clockUtc(),
                        appText = appText,
                    )
                ) {
                    is ScreenshotParseResult.Ok -> TestLabOpResult.Success(parsed.capture, outcome.requestId)
                    is ScreenshotParseResult.Failure -> TestLabOpResult.Failed(
                        outcome = if (parsed.isSecureWindow) "refused" else "failed",
                        exitCode = if (parsed.isSecureWindow) 16 else 1,
                        reason = parsed.message,
                    )
                }
            }

            else -> mapError(VERB_SCREENSHOT_CAPTURE, LabGrantTier.READ_ONLY, outcome)
        }
    }

    private fun markHighRiskGranted() {
        _highRiskGrantStatus.value = HighRiskGrantStatus.GRANTED
        if (_lastGrantRefusal.value?.requiredTier == LabGrantTier.HIGH_RISK) {
            _lastGrantRefusal.value = null
        }
    }

    private fun updateTargetInSnapshot(
        targetId: String,
        transform: (LabTargetItem) -> LabTargetItem,
    ) {
        val current = _snapshot.value
        val updatedTargets = current.targets.map { item ->
            if (item.targetId.equals(targetId, ignoreCase = true) ||
                item.displayName.equals(targetId, ignoreCase = true)
            ) {
                transform(item)
            } else {
                item
            }
        }
        _snapshot.value = current.copy(targets = updatedTargets)
    }

    private fun <T> mapError(
        verb: String,
        tier: LabGrantTier,
        outcome: BridgeCommandOutcome,
    ): TestLabOpResult<T> = when (outcome) {
        is BridgeCommandOutcome.MissingGrant -> {
            val refusal = LabAccessGateResolver.defaultRefusal(
                verb = verb,
                requiredTier = tier,
                appText = appText,
                reason = outcome.reason,
            )
            _lastGrantRefusal.value = refusal
            when (tier) {
                LabGrantTier.HIGH_RISK -> _highRiskGrantStatus.value = HighRiskGrantStatus.MISSING_GRANT
                LabGrantTier.EVERYDAY -> _everydayGrantStatus.value = HighRiskGrantStatus.MISSING_GRANT
                LabGrantTier.READ_ONLY -> Unit
            }
            TestLabOpResult.GrantRequired(refusal)
        }

        is BridgeCommandOutcome.AuthRejected -> {
            _highRiskGrantStatus.value = HighRiskGrantStatus.AUTH_REJECTED
            _everydayGrantStatus.value = HighRiskGrantStatus.AUTH_REJECTED
            TestLabOpResult.AuthRejected(outcome.kind, outcome.reason, outcome.httpEquivalentCode)
        }

        is BridgeCommandOutcome.Offline -> {
            TestLabOpResult.Offline(outcome.reason, outcome.detail)
        }

        is BridgeCommandOutcome.BridgeError -> {
            TestLabOpResult.Failed(outcome.outcome, outcome.exitCode, outcome.reason)
        }

        is BridgeCommandOutcome.Done -> {
            TestLabOpResult.Failed("failed", 1, appText.get(R.string.lab_msg_unexpected_reply))
        }
    }

    companion object {
        const val VERB_LAB_LIST = "lab list"
        const val VERB_LAB_HOLD = "lab hold"
        const val VERB_STAGE_WAKE = "stage wake"
        const val VERB_STAGE_SLEEP = "stage sleep"
        const val VERB_SCREENSHOT_CAPTURE = "screenshot capture"
    }
}
