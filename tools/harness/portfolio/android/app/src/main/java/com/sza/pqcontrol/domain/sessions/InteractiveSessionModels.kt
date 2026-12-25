package com.sza.pqcontrol.domain.sessions

import com.sza.pqcontrol.domain.model.ConnectionState

data class InteractiveAutoScrollState(
    val isFollowingBottom: Boolean = true,
    val unreadCount: Int = 0,
    val lastObservedSeq: Long = 0L,
    val lastObservedItemCount: Int = 0,
) {
    fun onUserScrolledUp(): InteractiveAutoScrollState =
        copy(isFollowingBottom = false)

    fun onReachedBottom(seq: Long, itemCount: Int): InteractiveAutoScrollState =
        copy(
            isFollowingBottom = true,
            unreadCount = 0,
            lastObservedSeq = maxOf(lastObservedSeq, seq),
            lastObservedItemCount = itemCount.coerceAtLeast(0),
        )

    fun onNewOutput(seq: Long, itemCount: Int): InteractiveAutoScrollState {
        val safeCount = itemCount.coerceAtLeast(0)
        val hasSeqAdvance = seq > lastObservedSeq
        val hasCountAdvance = safeCount > lastObservedItemCount
        if (!hasSeqAdvance && !hasCountAdvance) {
            return this
        }
        val delta = when {
            hasCountAdvance -> safeCount - lastObservedItemCount
            hasSeqAdvance -> 1
            else -> 0
        }
        return if (isFollowingBottom) {
            copy(
                unreadCount = 0,
                lastObservedSeq = maxOf(lastObservedSeq, seq),
                lastObservedItemCount = safeCount,
            )
        } else {
            copy(
                unreadCount = unreadCount + delta,
                lastObservedSeq = maxOf(lastObservedSeq, seq),
                lastObservedItemCount = safeCount,
            )
        }
    }
}

sealed interface SessionStopConfirmState {
    data object Hidden : SessionStopConfirmState

    data class AwaitingConfirm(
        val sessionId: String,
        val sessionTitle: String,
        val mode: RemoteSessionStopMode = RemoteSessionStopMode.GRACEFUL,
    ) : SessionStopConfirmState
}

enum class ReconnectBannerKind {
    NONE,
    ATTACHING,
    RECONNECTING_CATCH_UP,
    RESYNC_GAP_NOTICE,
    OFFLINE_DESKTOP_ALIVE,
    AUTH_REJECTED,
    MISSING_GRANT,
}

data class SessionReconnectBanner(
    val kind: ReconnectBannerKind,
    val message: String,
    val isProgressIndeterminate: Boolean,
    val isBlocking: Boolean = false,
)

object SessionReconnectBannerResolver {
    fun resolve(
        syncStatus: SessionSyncStatus,
        isCatchingUpOnResume: Boolean,
        connectionState: ConnectionState,
        lastErrorNotice: String? = null,
    ): SessionReconnectBanner {
        val detail = lastErrorNotice?.trim()?.takeIf { it.isNotEmpty() }
        if (connectionState is ConnectionState.AuthRejected || syncStatus == SessionSyncStatus.AUTH_REJECTED) {
            val message = detail
                ?: (connectionState as? ConnectionState.AuthRejected)?.reason?.takeIf { it.isNotBlank() }
                ?: "Device authentication rejected. Re-pair in PQShell External Control."
            return SessionReconnectBanner(
                kind = ReconnectBannerKind.AUTH_REJECTED,
                message = message,
                isProgressIndeterminate = false,
                isBlocking = false,
            )
        }
        if (syncStatus == SessionSyncStatus.MISSING_GRANT) {
            return SessionReconnectBanner(
                kind = ReconnectBannerKind.MISSING_GRANT,
                message = detail ?: "High-Risk Control grant required on PC to steer or stop this session.",
                isProgressIndeterminate = false,
                isBlocking = false,
            )
        }
        if (connectionState is ConnectionState.Offline ||
            connectionState is ConnectionState.Unpaired ||
            syncStatus == SessionSyncStatus.OFFLINE_DESKTOP_ALIVE
        ) {
            return SessionReconnectBanner(
                kind = ReconnectBannerKind.OFFLINE_DESKTOP_ALIVE,
                message = detail ?: "Reconnecting.. PC session continues uninterrupted.",
                isProgressIndeterminate = true,
                isBlocking = false,
            )
        }
        if (connectionState is ConnectionState.Connecting ||
            isCatchingUpOnResume ||
            syncStatus == SessionSyncStatus.RECONNECTING_CATCH_UP
        ) {
            return SessionReconnectBanner(
                kind = ReconnectBannerKind.RECONNECTING_CATCH_UP,
                message = "Catching up missed output from PC session..",
                isProgressIndeterminate = true,
                isBlocking = false,
            )
        }
        if (syncStatus == SessionSyncStatus.ATTACHING) {
            return SessionReconnectBanner(
                kind = ReconnectBannerKind.ATTACHING,
                message = "Attaching to live PC session..",
                isProgressIndeterminate = true,
                isBlocking = false,
            )
        }
        if (syncStatus == SessionSyncStatus.RESYNC_GAP_DETECTED) {
            return SessionReconnectBanner(
                kind = ReconnectBannerKind.RESYNC_GAP_NOTICE,
                message = "Reconnected - older output rotated on PC; showing latest buffer.",
                isProgressIndeterminate = false,
                isBlocking = false,
            )
        }
        return SessionReconnectBanner(
            kind = ReconnectBannerKind.NONE,
            message = "",
            isProgressIndeterminate = false,
            isBlocking = false,
        )
    }
}

data class SpecialKeyDispatchSpec(
    val key: RemoteSessionSpecialKey,
    val wireName: String,
    val label: String,
    val contentDescription: String,
    val isInterruptKey: Boolean,
)

object SessionSpecialKeyBarOrder {
    val KEYS: List<SpecialKeyDispatchSpec> = listOf(
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.TAB,
            wireName = RemoteSessionSpecialKey.TAB.wireName,
            label = "Tab",
            contentDescription = "Send Tab key",
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.CTRL_C,
            wireName = RemoteSessionSpecialKey.CTRL_C.wireName,
            label = "Ctrl+C",
            contentDescription = "Send Ctrl+C interrupt key",
            isInterruptKey = true,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.ESC,
            wireName = RemoteSessionSpecialKey.ESC.wireName,
            label = "Esc",
            contentDescription = "Send Escape key",
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.UP,
            wireName = RemoteSessionSpecialKey.UP.wireName,
            label = "Up",
            contentDescription = "Send Up arrow key",
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.DOWN,
            wireName = RemoteSessionSpecialKey.DOWN.wireName,
            label = "Down",
            contentDescription = "Send Down arrow key",
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.LEFT,
            wireName = RemoteSessionSpecialKey.LEFT.wireName,
            label = "Left",
            contentDescription = "Send Left arrow key",
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.RIGHT,
            wireName = RemoteSessionSpecialKey.RIGHT.wireName,
            label = "Right",
            contentDescription = "Send Right arrow key",
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.ENTER,
            wireName = RemoteSessionSpecialKey.ENTER.wireName,
            label = "Enter",
            contentDescription = "Send Enter key",
            isInterruptKey = false,
        ),
    )

    fun mapKey(key: RemoteSessionSpecialKey): SpecialKeyDispatchSpec =
        KEYS.first { it.key == key }
}

data class InteractiveSessionPerSessionUi(
    val viewMode: SessionViewMode = SessionViewMode.CHAT_STREAM,
    val expandedToolCallIds: Set<String> = emptySet(),
    val chatAutoScroll: InteractiveAutoScrollState = InteractiveAutoScrollState(),
    val rawAutoScroll: InteractiveAutoScrollState = InteractiveAutoScrollState(),
    val replyDraft: String = "",
    val isSendingInput: Boolean = false,
    val isStopping: Boolean = false,
    val isCatchingUpOnResume: Boolean = false,
    val inlineVoiceMessage: String? = null,
    val stopConfirm: SessionStopConfirmState = SessionStopConfirmState.Hidden,
    val feedback: SessionsUiFeedback? = null,
)

data class InteractiveSessionsUiState(
    val bySessionId: Map<String, InteractiveSessionPerSessionUi> = emptyMap(),
    val wasBackgrounded: Boolean = false,
) {
    fun forSession(
        sessionId: String,
        repositoryViewMode: SessionViewMode = SessionViewMode.CHAT_STREAM,
    ): InteractiveSessionPerSessionUi {
        val existing = bySessionId[sessionId]
        return existing ?: InteractiveSessionPerSessionUi(viewMode = repositoryViewMode)
    }
}
