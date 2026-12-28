package com.sza.pqcontrol.domain.sessions

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.text.AppText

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
    ATTACH_FAILED,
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
        text: AppText,
        lastErrorNotice: String? = null,
    ): SessionReconnectBanner {
        val detail = lastErrorNotice?.trim()?.takeIf { it.isNotEmpty() }
        if (connectionState is ConnectionState.AuthRejected || syncStatus == SessionSyncStatus.AUTH_REJECTED) {
            val message = detail
                ?: (connectionState as? ConnectionState.AuthRejected)?.reason?.takeIf { it.isNotBlank() }
                ?: text.get(R.string.sessions_banner_auth_rejected)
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
                message = detail ?: text.get(R.string.sessions_banner_missing_grant),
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
                message = detail ?: text.get(R.string.sessions_banner_offline_alive),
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
                message = text.get(R.string.sessions_banner_catching_up),
                isProgressIndeterminate = true,
                isBlocking = false,
            )
        }
        if (syncStatus == SessionSyncStatus.ATTACHING) {
            return SessionReconnectBanner(
                kind = ReconnectBannerKind.ATTACHING,
                message = text.get(R.string.sessions_banner_attaching),
                isProgressIndeterminate = true,
                isBlocking = false,
            )
        }
        if (syncStatus == SessionSyncStatus.RESYNC_GAP_DETECTED) {
            return SessionReconnectBanner(
                kind = ReconnectBannerKind.RESYNC_GAP_NOTICE,
                message = text.get(R.string.sessions_banner_resync_gap),
                isProgressIndeterminate = false,
                isBlocking = false,
            )
        }
        if (syncStatus == SessionSyncStatus.IDLE && detail != null) {
            return SessionReconnectBanner(
                kind = ReconnectBannerKind.ATTACH_FAILED,
                message = text.get(R.string.sessions_banner_attach_failed, detail),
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
    fun keys(text: AppText): List<SpecialKeyDispatchSpec> = listOf(
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.TAB,
            wireName = RemoteSessionSpecialKey.TAB.wireName,
            label = RemoteSessionSpecialKey.TAB.label(text),
            contentDescription = text.get(R.string.session_key_cd_tab),
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.CTRL_C,
            wireName = RemoteSessionSpecialKey.CTRL_C.wireName,
            label = RemoteSessionSpecialKey.CTRL_C.label(text),
            contentDescription = text.get(R.string.session_key_cd_ctrl_c),
            isInterruptKey = true,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.ESC,
            wireName = RemoteSessionSpecialKey.ESC.wireName,
            label = RemoteSessionSpecialKey.ESC.label(text),
            contentDescription = text.get(R.string.session_key_cd_esc),
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.UP,
            wireName = RemoteSessionSpecialKey.UP.wireName,
            label = RemoteSessionSpecialKey.UP.label(text),
            contentDescription = text.get(R.string.session_key_cd_up),
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.DOWN,
            wireName = RemoteSessionSpecialKey.DOWN.wireName,
            label = RemoteSessionSpecialKey.DOWN.label(text),
            contentDescription = text.get(R.string.session_key_cd_down),
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.LEFT,
            wireName = RemoteSessionSpecialKey.LEFT.wireName,
            label = RemoteSessionSpecialKey.LEFT.label(text),
            contentDescription = text.get(R.string.session_key_cd_left),
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.RIGHT,
            wireName = RemoteSessionSpecialKey.RIGHT.wireName,
            label = RemoteSessionSpecialKey.RIGHT.label(text),
            contentDescription = text.get(R.string.session_key_cd_right),
            isInterruptKey = false,
        ),
        SpecialKeyDispatchSpec(
            key = RemoteSessionSpecialKey.ENTER,
            wireName = RemoteSessionSpecialKey.ENTER.wireName,
            label = RemoteSessionSpecialKey.ENTER.label(text),
            contentDescription = text.get(R.string.session_key_cd_enter),
            isInterruptKey = false,
        ),
    )

    fun mapKey(key: RemoteSessionSpecialKey, text: AppText): SpecialKeyDispatchSpec =
        keys(text).first { it.key == key }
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
