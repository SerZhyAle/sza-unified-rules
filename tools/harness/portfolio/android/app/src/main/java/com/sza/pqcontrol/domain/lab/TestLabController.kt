package com.sza.pqcontrol.domain.lab

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.lab.TestLabRepository
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.reader.ImageZoomMath
import com.sza.pqcontrol.reader.ImageZoomState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * Coordinates the Mobile Test Lab & Stage Viewer screen state:
 * - Strictly passive lab refresh (never wakes sleeping stages).
 * - Owner Hold toggle (Everyday Control grant, no self-widening).
 * - Stage Wake / Sleep (High-Risk Control grant, explicit PC memory reclamation feedback).
 * - On-demand pinch-zoomable screenshot viewer (zero continuous video streaming).
 */
class TestLabController(
    private val repository: TestLabRepository,
    private val appText: AppText,
    private val isOnlineProvider: () -> Boolean,
) {
    private val _state = MutableStateFlow(TestLabPanelState())
    val state: StateFlow<TestLabPanelState> = _state.asStateFlow()

    fun open(targetId: String? = null) {
        val cleanTarget = targetId?.trim()?.takeIf { it.isNotEmpty() }
        _state.update { current ->
            current.copy(
                isOpen = true,
                selectedTargetId = cleanTarget ?: current.selectedTargetId ?: current.snapshot.targets.firstOrNull()?.targetId,
                snapshot = repository.snapshot.value.takeIf { it.targets.isNotEmpty() || current.snapshot.targets.isEmpty() } ?: current.snapshot,
                highRiskGrantStatus = repository.highRiskGrantStatus.value,
                everydayGrantStatus = repository.everydayGrantStatus.value,
                lastGrantRefusal = repository.lastGrantRefusal.value,
            )
        }
    }

    fun close() {
        _state.update { current ->
            current.copy(
                isOpen = false,
                screenshotViewer = StageScreenshotViewerState.Hidden,
            )
        }
    }

    fun selectTarget(targetId: String) {
        _state.update { it.copy(selectedTargetId = targetId) }
    }

    fun setFilter(filter: LabTargetFilter) {
        _state.update { it.copy(filter = filter) }
    }

    fun updateSearchQuery(query: String) {
        _state.update { it.copy(searchQuery = query) }
    }

    fun dismissFeedback() {
        _state.update { it.copy(feedback = null, lastError = null) }
    }

    suspend fun refreshLab() {
        if (!isOnlineProvider()) {
            _state.update { current ->
                current.copy(
                    isRefreshing = false,
                    feedback = LabOpFeedback(
                        message = appText.get(R.string.lab_msg_offline_cached),
                        tone = LabFeedbackTone.WARNING,
                    ),
                )
            }
            return
        }
        if (_state.value.isRefreshing) return

        _state.update { it.copy(isRefreshing = true, lastError = null) }
        when (val result = repository.refreshLab()) {
            is TestLabOpResult.Success -> {
                _state.update { current ->
                    val nextSelected = current.selectedTargetId?.takeIf { sel ->
                        result.data.targets.any { it.targetId.equals(sel, ignoreCase = true) }
                    } ?: result.data.targets.firstOrNull()?.targetId
                    current.copy(
                        isRefreshing = false,
                        snapshot = result.data,
                        selectedTargetId = nextSelected,
                        highRiskGrantStatus = repository.highRiskGrantStatus.value,
                        everydayGrantStatus = repository.everydayGrantStatus.value,
                        lastGrantRefusal = repository.lastGrantRefusal.value,
                        lastError = null,
                    )
                }
            }

            is TestLabOpResult.GrantRequired -> applyGrantRefusal(result.refusal)

            is TestLabOpResult.AuthRejected -> {
                _state.update {
                    it.copy(
                        isRefreshing = false,
                        lastError = result.reason,
                        feedback = LabOpFeedback(result.reason, LabFeedbackTone.ERROR),
                    )
                }
            }

            is TestLabOpResult.Offline -> {
                _state.update {
                    it.copy(
                        isRefreshing = false,
                        feedback = LabOpFeedback(
                            message = result.detail?.takeIf { d -> d.isNotBlank() }
                                ?: appText.get(R.string.lab_msg_offline_kept),
                            tone = LabFeedbackTone.WARNING,
                        ),
                    )
                }
            }

            is TestLabOpResult.InvalidInput -> {
                _state.update {
                    it.copy(
                        isRefreshing = false,
                        lastError = result.reason,
                        feedback = LabOpFeedback(result.reason, LabFeedbackTone.ERROR),
                    )
                }
            }

            is TestLabOpResult.Failed -> {
                _state.update {
                    it.copy(
                        isRefreshing = false,
                        lastError = result.reason,
                        feedback = LabOpFeedback(result.reason, LabFeedbackTone.ERROR),
                    )
                }
            }
        }
    }

    suspend fun toggleOwnerHold(
        target: LabTargetItem,
        note: String = "",
    ) {
        if (!isOnlineProvider()) {
            emitOfflineFeedback(appText.get(R.string.lab_msg_action_hold))
            return
        }
        if (_state.value.everydayGrantStatus == HighRiskGrantStatus.MISSING_GRANT) {
            val refusal = repository.lastGrantRefusal.value?.takeIf { it.requiredTier == LabGrantTier.EVERYDAY }
                ?: LabAccessGateResolver.defaultRefusal("lab hold", LabGrantTier.EVERYDAY, appText)
            applyGrantRefusal(refusal)
            return
        }
        val nextHold = !target.isOwnerHeld
        if (!tryMarkBusy(target.targetId)) return
        try {
            when (val result = repository.setOwnerHold(target.targetId, nextHold, note)) {
                is TestLabOpResult.Success -> {
                    _state.update { current ->
                        current.copy(
                            snapshot = repository.snapshot.value,
                            everydayGrantStatus = repository.everydayGrantStatus.value,
                            lastGrantRefusal = repository.lastGrantRefusal.value,
                            feedback = LabOpFeedback(
                                message = result.data.message,
                                tone = LabFeedbackTone.SUCCESS,
                            ),
                        )
                    }
                }

                is TestLabOpResult.GrantRequired -> applyGrantRefusal(result.refusal)
                is TestLabOpResult.AuthRejected -> emitErrorFeedback(result.reason)
                is TestLabOpResult.Offline -> emitOfflineFeedback(appText.get(R.string.lab_msg_action_hold))
                is TestLabOpResult.InvalidInput -> emitErrorFeedback(result.reason)
                is TestLabOpResult.Failed -> emitErrorFeedback(result.reason)
            }
        } finally {
            clearBusy(target.targetId)
        }
    }

    suspend fun wakeStage(target: LabTargetItem) {
        if (!target.supportsWakeSleep) {
            emitErrorFeedback(appText.get(R.string.lab_msg_no_wake, target.displayName))
            return
        }
        if (!isOnlineProvider()) {
            emitOfflineFeedback(appText.get(R.string.lab_msg_action_wake, target.displayName))
            return
        }
        if (_state.value.highRiskGrantStatus == HighRiskGrantStatus.MISSING_GRANT) {
            val refusal = repository.lastGrantRefusal.value?.takeIf { it.requiredTier == LabGrantTier.HIGH_RISK }
                ?: LabAccessGateResolver.defaultRefusal("stage wake", LabGrantTier.HIGH_RISK, appText)
            applyGrantRefusal(refusal)
            return
        }
        if (!tryMarkBusy(target.targetId)) return
        try {
            when (val result = repository.wakeStage(target.targetId)) {
                is TestLabOpResult.Success -> {
                    val ack = result.data
                    _state.update { current ->
                        current.copy(
                            snapshot = repository.snapshot.value,
                            highRiskGrantStatus = repository.highRiskGrantStatus.value,
                            lastGrantRefusal = repository.lastGrantRefusal.value,
                            feedback = LabOpFeedback(
                                message = ack.message,
                                tone = if (ack.skippedOwnerHold) LabFeedbackTone.WARNING else LabFeedbackTone.SUCCESS,
                            ),
                        )
                    }
                }

                is TestLabOpResult.GrantRequired -> applyGrantRefusal(result.refusal)
                is TestLabOpResult.AuthRejected -> emitErrorFeedback(result.reason)
                is TestLabOpResult.Offline -> emitOfflineFeedback(appText.get(R.string.lab_msg_action_wake, target.displayName))
                is TestLabOpResult.InvalidInput -> emitErrorFeedback(result.reason)
                is TestLabOpResult.Failed -> emitErrorFeedback(result.reason)
            }
        } finally {
            clearBusy(target.targetId)
        }
    }

    suspend fun sleepStage(target: LabTargetItem) {
        if (!target.supportsWakeSleep) {
            emitErrorFeedback(appText.get(R.string.lab_msg_no_sleep, target.displayName))
            return
        }
        if (!isOnlineProvider()) {
            emitOfflineFeedback(appText.get(R.string.lab_msg_action_sleep, target.displayName))
            return
        }
        if (_state.value.highRiskGrantStatus == HighRiskGrantStatus.MISSING_GRANT) {
            val refusal = repository.lastGrantRefusal.value?.takeIf { it.requiredTier == LabGrantTier.HIGH_RISK }
                ?: LabAccessGateResolver.defaultRefusal("stage sleep", LabGrantTier.HIGH_RISK, appText)
            applyGrantRefusal(refusal)
            return
        }
        if (!tryMarkBusy(target.targetId)) return
        try {
            when (val result = repository.sleepStage(target.targetId)) {
                is TestLabOpResult.Success -> {
                    val ack = result.data
                    _state.update { current ->
                        current.copy(
                            snapshot = repository.snapshot.value,
                            highRiskGrantStatus = repository.highRiskGrantStatus.value,
                            lastGrantRefusal = repository.lastGrantRefusal.value,
                            feedback = LabOpFeedback(
                                message = ack.message,
                                tone = if (ack.skippedOwnerHold) LabFeedbackTone.WARNING else LabFeedbackTone.SUCCESS,
                            ),
                        )
                    }
                }

                is TestLabOpResult.GrantRequired -> applyGrantRefusal(result.refusal)
                is TestLabOpResult.AuthRejected -> emitErrorFeedback(result.reason)
                is TestLabOpResult.Offline -> emitOfflineFeedback(appText.get(R.string.lab_msg_action_sleep, target.displayName))
                is TestLabOpResult.InvalidInput -> emitErrorFeedback(result.reason)
                is TestLabOpResult.Failed -> emitErrorFeedback(result.reason)
            }
        } finally {
            clearBusy(target.targetId)
        }
    }

    suspend fun captureScreenshot(target: LabTargetItem) {
        if (!target.supportsScreenshot) {
            emitErrorFeedback(appText.get(R.string.lab_msg_no_screenshot, target.displayName))
            return
        }
        if (target.state.isSleeping) {
            _state.update {
                it.copy(
                    screenshotViewer = StageScreenshotViewerState.Error(
                        targetId = target.targetId,
                        targetName = target.displayName,
                        message = appText.get(R.string.lab_msg_sleeping_capture, target.displayName),
                        canRetry = false,
                        isSleepingStage = true,
                        isOffline = false,
                    ),
                )
            }
            return
        }
        if (!isOnlineProvider()) {
            _state.update {
                it.copy(
                    screenshotViewer = StageScreenshotViewerState.Error(
                        targetId = target.targetId,
                        targetName = target.displayName,
                        message = appText.get(R.string.lab_msg_capture_offline),
                        canRetry = true,
                        isSleepingStage = false,
                        isOffline = true,
                    ),
                )
            }
            return
        }

        val currentViewer = _state.value.screenshotViewer
        if (currentViewer is StageScreenshotViewerState.Ready &&
            currentViewer.capture.targetId.equals(target.targetId, ignoreCase = true)
        ) {
            _state.update {
                it.copy(screenshotViewer = currentViewer.copy(isRefreshing = true))
            }
        } else {
            _state.update {
                it.copy(
                    screenshotViewer = StageScreenshotViewerState.Loading(
                        targetId = target.targetId,
                        targetName = target.displayName,
                    ),
                )
            }
        }

        when (val result = repository.captureScreenshot(target)) {
            is TestLabOpResult.Success -> {
                _state.update {
                    it.copy(
                        screenshotViewer = StageScreenshotViewerState.Ready(
                            capture = result.data,
                            zoom = ImageZoomState(),
                            isRefreshing = false,
                        ),
                    )
                }
            }

            is TestLabOpResult.Offline -> {
                _state.update {
                    it.copy(
                        screenshotViewer = StageScreenshotViewerState.Error(
                            targetId = target.targetId,
                            targetName = target.displayName,
                            message = result.detail?.takeIf { d -> d.isNotBlank() }
                                ?: appText.get(R.string.lab_msg_capture_dropped),
                            canRetry = true,
                            isOffline = true,
                        ),
                    )
                }
            }

            is TestLabOpResult.GrantRequired -> {
                applyGrantRefusal(result.refusal)
                _state.update {
                    it.copy(
                        screenshotViewer = StageScreenshotViewerState.Error(
                            targetId = target.targetId,
                            targetName = target.displayName,
                            message = result.refusal.userGuidance,
                            canRetry = false,
                        ),
                    )
                }
            }

            is TestLabOpResult.AuthRejected -> {
                _state.update {
                    it.copy(
                        screenshotViewer = StageScreenshotViewerState.Error(
                            targetId = target.targetId,
                            targetName = target.displayName,
                            message = result.reason,
                            canRetry = false,
                        ),
                    )
                }
            }

            is TestLabOpResult.InvalidInput -> {
                _state.update {
                    it.copy(
                        screenshotViewer = StageScreenshotViewerState.Error(
                            targetId = target.targetId,
                            targetName = target.displayName,
                            message = result.reason,
                            canRetry = false,
                        ),
                    )
                }
            }

            is TestLabOpResult.Failed -> {
                val viewerError = when {
                    result.reason.equals("secure-window", ignoreCase = true) -> StageScreenshotViewerState.Error(
                        targetId = target.targetId,
                        targetName = target.displayName,
                        message = appText.get(R.string.lab_msg_secure_window, target.displayName),
                        canRetry = true,
                        isSleepingStage = false,
                        isOffline = false,
                    )

                    result.reason.equals("target-sleeping", ignoreCase = true) -> StageScreenshotViewerState.Error(
                        targetId = target.targetId,
                        targetName = target.displayName,
                        message = appText.get(R.string.lab_msg_sleeping_capture, target.displayName),
                        canRetry = false,
                        isSleepingStage = true,
                        isOffline = false,
                    )

                    else -> StageScreenshotViewerState.Error(
                        targetId = target.targetId,
                        targetName = target.displayName,
                        message = result.reason,
                        canRetry = true,
                    )
                }
                _state.update { it.copy(screenshotViewer = viewerError) }
            }
        }
    }

    suspend fun refreshActiveScreenshot() {
        val viewer = _state.value.screenshotViewer
        val targetId = when (viewer) {
            is StageScreenshotViewerState.Ready -> viewer.capture.targetId
            is StageScreenshotViewerState.Error -> viewer.targetId
            is StageScreenshotViewerState.Loading -> viewer.targetId
            StageScreenshotViewerState.Hidden -> return
        }
        val target = _state.value.snapshot.targets.firstOrNull {
            it.targetId.equals(targetId, ignoreCase = true)
        } ?: return
        captureScreenshot(target)
    }

    fun dismissScreenshotViewer() {
        _state.update { it.copy(screenshotViewer = StageScreenshotViewerState.Hidden) }
    }

    fun updateScreenshotTransform(
        zoomFactor: Float,
        panDeltaX: Float,
        panDeltaY: Float,
        viewportWidthPx: Float,
        viewportHeightPx: Float,
    ) {
        _state.update { current ->
            val viewer = current.screenshotViewer as? StageScreenshotViewerState.Ready ?: return@update current
            val nextZoom = ImageZoomMath.applyTransform(
                current = viewer.zoom,
                zoomFactor = zoomFactor,
                panDeltaX = panDeltaX,
                panDeltaY = panDeltaY,
                viewportWidthPx = viewportWidthPx,
                viewportHeightPx = viewportHeightPx,
            )
            current.copy(screenshotViewer = viewer.copy(zoom = nextZoom))
        }
    }

    fun toggleScreenshotDoubleTap() {
        _state.update { current ->
            val viewer = current.screenshotViewer as? StageScreenshotViewerState.Ready ?: return@update current
            current.copy(screenshotViewer = viewer.copy(zoom = ImageZoomMath.toggleDoubleTap(viewer.zoom)))
        }
    }

    fun resetScreenshotZoom() {
        _state.update { current ->
            val viewer = current.screenshotViewer as? StageScreenshotViewerState.Ready ?: return@update current
            current.copy(screenshotViewer = viewer.copy(zoom = ImageZoomMath.reset()))
        }
    }

    fun stepScreenshotZoom(
        zoomIn: Boolean,
        viewportWidthPx: Float = 0f,
        viewportHeightPx: Float = 0f,
    ) {
        val factor = if (zoomIn) 1.5f else (1f / 1.5f)
        updateScreenshotTransform(
            zoomFactor = factor,
            panDeltaX = 0f,
            panDeltaY = 0f,
            viewportWidthPx = viewportWidthPx,
            viewportHeightPx = viewportHeightPx,
        )
    }

    private fun tryMarkBusy(targetId: String): Boolean {
        var acquired = false
        _state.update { current ->
            if (targetId in current.busyTargetIds) {
                current
            } else {
                acquired = true
                current.copy(busyTargetIds = current.busyTargetIds + targetId)
            }
        }
        return acquired
    }

    private fun clearBusy(targetId: String) {
        _state.update { current ->
            current.copy(busyTargetIds = current.busyTargetIds - targetId)
        }
    }

    private fun applyGrantRefusal(refusal: LabGrantRefusalInfo) {
        _state.update { current ->
            current.copy(
                isRefreshing = false,
                highRiskGrantStatus = repository.highRiskGrantStatus.value,
                everydayGrantStatus = repository.everydayGrantStatus.value,
                lastGrantRefusal = refusal.copy(canSelfWiden = false),
                feedback = LabOpFeedback(
                    message = refusal.userGuidance,
                    tone = LabFeedbackTone.WARNING,
                ),
            )
        }
    }

    private fun emitOfflineFeedback(actionLabel: String) {
        _state.update {
            it.copy(
                feedback = LabOpFeedback(
                    message = appText.get(R.string.lab_msg_offline_action, actionLabel),
                    tone = LabFeedbackTone.WARNING,
                ),
            )
        }
    }

    private fun emitErrorFeedback(message: String) {
        _state.update {
            it.copy(
                lastError = message,
                feedback = LabOpFeedback(
                    message = message,
                    tone = LabFeedbackTone.ERROR,
                ),
            )
        }
    }
}
