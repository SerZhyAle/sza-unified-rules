package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.data.sessions.RemoteSessionsRepository
import com.sza.pqcontrol.data.sessions.RemoteSessionsTransport
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.sessions.DesktopSessionState
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.domain.sessions.InteractiveSessionController
import com.sza.pqcontrol.domain.sessions.ReconnectBannerKind
import com.sza.pqcontrol.domain.sessions.RemoteSessionOpResult
import com.sza.pqcontrol.domain.sessions.RemoteSessionSpecialKey
import com.sza.pqcontrol.domain.sessions.SessionChatItem
import com.sza.pqcontrol.domain.sessions.SessionReconnectBannerResolver
import com.sza.pqcontrol.domain.sessions.SessionSpecialKeyBarOrder
import com.sza.pqcontrol.domain.sessions.SessionStopConfirmState
import com.sza.pqcontrol.domain.sessions.SessionSyncStatus
import com.sza.pqcontrol.domain.sessions.SessionViewMode
import com.sza.pqcontrol.domain.sessions.ToolCallStatus
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineDictationTarget
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.UnavailableInlineVoiceDictationSeam
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

private class FakeInteractiveSessionTransport : RemoteSessionsTransport {
    private val _connectionState = MutableStateFlow<ConnectionState>(
        ConnectionState.Connected(EndpointKind.LAN, "192.168.1.50", 8443, 1_000L),
    )
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()

    private val _streamEvents = MutableSharedFlow<WireStreamEvent>(extraBufferCapacity = 32)
    override val streamEvents: SharedFlow<WireStreamEvent> = _streamEvents.asSharedFlow()

    override val isOnline: Boolean
        get() = _connectionState.value is ConnectionState.Connected

    val recordedCalls = mutableListOf<Pair<String, Map<String, String>>>()
    var handler: (String, Map<String, String>) -> BridgeCommandOutcome = { verb, _ ->
        BridgeCommandOutcome.BridgeError("failed", 1, "Unhandled: $verb")
    }

    fun setConnection(state: ConnectionState) {
        _connectionState.value = state
    }

    suspend fun emitStreamEvent(event: WireStreamEvent) {
        _streamEvents.emit(event)
    }

    override suspend fun sendCommand(
        verb: String,
        args: Map<String, String>,
    ): BridgeCommandOutcome {
        recordedCalls.add(verb to args)
        if (!isOnline) {
            return BridgeCommandOutcome.Offline(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "PC bridge offline")
        }
        return handler(verb, args)
    }
}

class InteractiveSessionStreamAndReplyTest {
    private val ruText = XmlAppText("values-ru")

    @Test
    fun retainsViewModeToggleExpandedToolPillsAutoScrollAndReplyDraft() = runTest {
        val transport = FakeInteractiveSessionTransport()
        val repo = RemoteSessionsRepository(transport, text = ruText, clockUtc = { "2026-12-25T19:00:00Z" })
        val controller = InteractiveSessionController(
            repository = repo,
            isOnlineProvider = { transport.isOnline },
            text = ruText,
        )

        transport.handler = { verb, _ ->
            when (verb) {
                "session attach" -> BridgeCommandOutcome.Done(
                    "req-attach",
                    """{"id":"s-1","project":"canon","state":"running","waiting":false,"sinceSeq":0,"oldestSequence":1,"latestSequence":2,"resyncRequired":false,"truncated":false,"chunks":[{"seq":1,"timestampUtc":"2026-12-25T19:00:00Z","text":"Starting step\n"},{"seq":2,"timestampUtc":"2026-12-25T19:00:01Z","text":"Running tool\n"}]}""",
                    "ok",
                )

                "session input" -> BridgeCommandOutcome.Done("req-in", "{}", "ok")
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }

        assertTrue(repo.attachSession("s-1") is RemoteSessionOpResult.Success)
        controller.observeOutputUpdates(repo.attachedSessions.value)
        assertEquals(SessionViewMode.CHAT_STREAM, controller.state.value.forSession("s-1").viewMode)

        controller.toggleToolCallExpanded("s-1", "pill-1")
        controller.updateReplyDraft("s-1", "keep this draft")
        controller.onUserScrolledUp("s-1", SessionViewMode.CHAT_STREAM)

        // Toggle Chat Stream -> Raw Terminal -> Chat Stream and confirm all per-session state survives.
        controller.toggleViewMode("s-1")
        assertEquals(SessionViewMode.RAW_TERMINAL, controller.state.value.forSession("s-1").viewMode)
        assertEquals(SessionViewMode.RAW_TERMINAL, repo.attachedSessions.value["s-1"]?.viewMode)
        assertTrue("pill-1" in controller.state.value.forSession("s-1").expandedToolCallIds)
        assertEquals("keep this draft", controller.state.value.forSession("s-1").replyDraft)
        assertFalse(controller.state.value.forSession("s-1").chatAutoScroll.isFollowingBottom)

        controller.toggleViewMode("s-1")
        assertEquals(SessionViewMode.CHAT_STREAM, controller.state.value.forSession("s-1").viewMode)
        assertTrue("pill-1" in controller.state.value.forSession("s-1").expandedToolCallIds)
        assertEquals("keep this draft", controller.state.value.forSession("s-1").replyDraft)
        assertFalse(controller.state.value.forSession("s-1").chatAutoScroll.isFollowingBottom)

        // Inline voice dictation appends without auto-sending and returns false when unavailable.
        assertFalse(
            controller.invokeReplyVoiceDictation(
                sessionId = "s-1",
                projectKey = "canon",
                ticketId = "CANONR-1068",
                voiceCaptureSeam = null,
                inlineVoiceSeam = UnavailableInlineVoiceDictationSeam,
            ),
        )
        var capturedTarget: InlineDictationTarget? = null
        val voiceSeam = object : InlineVoiceDictationSeam {
            override val isAvailable: Boolean = true
            override fun startDictation(
                request: InlineDictationRequest,
                onResult: (InlineDictationResult) -> Unit,
            ) {
                capturedTarget = request.target
                onResult(InlineDictationResult.Transcript("please continue"))
            }
        }
        val unusedCapture = object : VoiceCaptureSeam {
            override val isAvailable: Boolean = false
            override fun openVoiceCapture(preselectedProject: String?) = Unit
        }
        assertTrue(
            controller.invokeReplyVoiceDictation(
                sessionId = "s-1",
                projectKey = "canon",
                ticketId = "CANONR-1068",
                voiceCaptureSeam = unusedCapture,
                inlineVoiceSeam = voiceSeam,
            ),
        )
        assertEquals(InlineDictationTarget.SESSION_REPLY, capturedTarget)
        assertEquals("keep this draft please continue", controller.state.value.forSession("s-1").replyDraft)

        // Offline send preserves draft; online send dispatches text+enter and clears draft.
        transport.setConnection(ConnectionState.Offline(2_000L, OfflineReason.STREAM_DROPPED, "drop"))
        assertTrue(controller.sendTypedReply("s-1") is RemoteSessionOpResult.Offline)
        assertEquals("keep this draft please continue", controller.state.value.forSession("s-1").replyDraft)

        transport.setConnection(ConnectionState.Connected(EndpointKind.LAN, "192.168.1.50", 8443, 3_000L))
        assertTrue(controller.sendTypedReply("s-1") is RemoteSessionOpResult.Success)
        assertEquals("", controller.state.value.forSession("s-1").replyDraft)
        assertEquals(
            "session input" to mapOf("session" to "s-1", "text" to "keep this draft please continue", "key" to "enter"),
            transport.recordedCalls.last(),
        )
    }

    @Test
    fun togglesToolCallPillExpandCollapseAcrossLiveChunks() = runTest {
        val transport = FakeInteractiveSessionTransport()
        val repo = RemoteSessionsRepository(transport, text = ruText, clockUtc = { "2026-12-25T19:01:00Z" })
        val controller = InteractiveSessionController(
            repository = repo,
            isOnlineProvider = { transport.isOnline },
            text = ruText,
        )

        val pill = SessionChatItem.ToolCallPill(
            id = "chat-2",
            seq = 2L,
            timestampUtc = "2026-12-25T19:01:00Z",
            toolName = "Read",
            summary = "README.md",
            details = "line 1\nline 2",
            status = ToolCallStatus.COMPLETED,
            isExpandedByDefault = false,
        )
        assertFalse(controller.isToolCallExpanded("s-2", pill))

        controller.toggleToolCallExpanded("s-2", pill.id)
        assertTrue(controller.isToolCallExpanded("s-2", pill))

        transport.handler = { verb, _ ->
            when (verb) {
                "session attach" -> BridgeCommandOutcome.Done(
                    "req-attach",
                    """{"id":"s-2","project":"canon","state":"running","waiting":false,"sinceSeq":0,"oldestSequence":1,"latestSequence":2,"resyncRequired":false,"truncated":false,"chunks":[{"seq":1,"timestampUtc":"2026-12-25T19:01:00Z","text":"First line\n"},{"seq":2,"timestampUtc":"2026-12-25T19:01:01Z","text":"Second line\n"}]}""",
                    "ok",
                )

                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }

        val job = repo.startObserving(this)
        runCurrent()
        assertTrue(repo.attachSession("s-2") is RemoteSessionOpResult.Success)
        controller.observeOutputUpdates(repo.attachedSessions.value)
        controller.onUserScrolledUp("s-2", SessionViewMode.CHAT_STREAM)

        transport.emitStreamEvent(
            WireStreamEvent(
                topic = "terminal",
                eventType = "terminal.output",
                entityId = "s-2",
                timestampUtc = "2026-12-25T19:01:02Z",
                dataJson = """{"sessionId":"s-2","firstSequence":3,"lastSequence":3,"text":"Live line 3\n"}""",
            ),
        )
        runCurrent()
        controller.observeOutputUpdates(repo.attachedSessions.value)
        job.cancel()

        assertTrue(controller.isToolCallExpanded("s-2", pill))
        assertTrue(controller.state.value.forSession("s-2").chatAutoScroll.unreadCount > 0)

        controller.jumpToLatest("s-2", SessionViewMode.CHAT_STREAM, 3L, 3)
        assertTrue(controller.state.value.forSession("s-2").chatAutoScroll.isFollowingBottom)
        assertEquals(0, controller.state.value.forSession("s-2").chatAutoScroll.unreadCount)

        controller.toggleToolCallExpanded("s-2", pill.id)
        assertFalse(controller.isToolCallExpanded("s-2", pill))
    }

    @Test
    fun dispatchesAllEightSpecialKeysAndQuickPromptChipsWithExactWireMapping() = runTest {
        val transport = FakeInteractiveSessionTransport()
        val repo = RemoteSessionsRepository(transport, text = ruText)
        val controller = InteractiveSessionController(
            repository = repo,
            isOnlineProvider = { transport.isOnline },
            text = ruText,
        )
        transport.handler = { _, _ -> BridgeCommandOutcome.Done("req-ok", "{}", "ok") }

        val expectedOrder = listOf(
            RemoteSessionSpecialKey.TAB to "tab",
            RemoteSessionSpecialKey.CTRL_C to "ctrl-c",
            RemoteSessionSpecialKey.ESC to "esc",
            RemoteSessionSpecialKey.UP to "up",
            RemoteSessionSpecialKey.DOWN to "down",
            RemoteSessionSpecialKey.LEFT to "left",
            RemoteSessionSpecialKey.RIGHT to "right",
            RemoteSessionSpecialKey.ENTER to "enter",
        )
        assertEquals(expectedOrder.map { it.first }, SessionSpecialKeyBarOrder.keys(ruText).map { it.key })

        for ((key, wireName) in expectedOrder) {
            val result = controller.sendSpecialKey("s-keys", key)
            assertTrue(result is RemoteSessionOpResult.Success)
            assertEquals(wireName, SessionSpecialKeyBarOrder.mapKey(key, ruText).wireName)
        }
        val dispatchedKeys = transport.recordedCalls.map { it.second["key"] }
        assertEquals(expectedOrder.map { it.second }, dispatchedKeys)
        assertTrue(SessionSpecialKeyBarOrder.mapKey(RemoteSessionSpecialKey.CTRL_C, ruText).isInterruptKey)
        assertFalse(SessionSpecialKeyBarOrder.mapKey(RemoteSessionSpecialKey.TAB, ruText).isInterruptKey)

        val yesChip = SessionChatItem.QuickPromptChip(
            id = "chip-yes",
            seq = 10L,
            timestampUtc = "2026-12-25T19:02:00Z",
            label = "Yes",
            inputText = "y",
            specialKey = RemoteSessionSpecialKey.ENTER,
        )
        assertTrue(controller.sendQuickPromptChip("s-keys", yesChip) is RemoteSessionOpResult.Success)
        assertEquals(
            "session input" to mapOf("session" to "s-keys", "text" to "y", "key" to "enter"),
            transport.recordedCalls.last(),
        )
    }

    @Test
    fun enforcesSafeInterruptAndExplicitStopConfirmationFlow() = runTest {
        val transport = FakeInteractiveSessionTransport()
        val repo = RemoteSessionsRepository(transport, text = ruText)
        val controller = InteractiveSessionController(
            repository = repo,
            isOnlineProvider = { transport.isOnline },
            text = ruText,
        )
        transport.handler = { _, _ -> BridgeCommandOutcome.Done("req-stop", "{}", "ok") }

        // Direct confirm without requesting confirmation first must fail and send zero commands.
        assertTrue(controller.confirmStopSession("s-stop") is RemoteSessionOpResult.InvalidInput)
        assertEquals(0, transport.recordedCalls.size)

        // Requesting Stop enters AwaitingConfirm and sends zero bridge commands.
        controller.requestStopSession("s-stop", "canon: CANONR-1068")
        assertTrue(controller.state.value.forSession("s-stop").stopConfirm is SessionStopConfirmState.AwaitingConfirm)
        assertEquals(0, transport.recordedCalls.size)

        // Cancelling clears confirmation with zero bridge commands.
        controller.cancelStopSession("s-stop")
        assertEquals(SessionStopConfirmState.Hidden, controller.state.value.forSession("s-stop").stopConfirm)
        assertEquals(0, transport.recordedCalls.size)

        // Explicit Interrupt (Ctrl+C) dispatches mode=interrupt.
        assertTrue(controller.sendInterrupt("s-stop") is RemoteSessionOpResult.Success)
        assertEquals(
            "session stop" to mapOf("session" to "s-stop", "mode" to "interrupt"),
            transport.recordedCalls.last(),
        )

        // Request + Confirm dispatches mode=graceful and clears dialog.
        controller.requestStopSession("s-stop", "canon: CANONR-1068")
        assertTrue(controller.confirmStopSession("s-stop") is RemoteSessionOpResult.Success)
        assertEquals(SessionStopConfirmState.Hidden, controller.state.value.forSession("s-stop").stopConfirm)
        assertEquals(
            "session stop" to mapOf("session" to "s-stop", "mode" to "graceful"),
            transport.recordedCalls.last(),
        )

        // Missing High-Risk grant maps to warning without retry or self-widening.
        transport.handler = { _, _ ->
            BridgeCommandOutcome.MissingGrant("session stop", "high-risk-grant-required", 403)
        }
        val denied = controller.sendInterrupt("s-stop")
        assertTrue(denied is RemoteSessionOpResult.HighRiskGrantRequired)
        assertFalse((denied as RemoteSessionOpResult.HighRiskGrantRequired).refusal.canSelfWiden)
        assertEquals(HighRiskGrantStatus.MISSING_GRANT, repo.highRiskGrantStatus.value)
        assertEquals(3, transport.recordedCalls.size)
    }

    @Test
    fun handlesLifecycleLockUnlockAndNetworkDropReconnectCatchUpWithoutStoppingPcSession() = runTest {
        val transport = FakeInteractiveSessionTransport()
        val repo = RemoteSessionsRepository(transport, text = ruText, clockUtc = { "2026-12-25T19:03:00Z" })
        var reconnectTriggeredCount = 0
        val controller = InteractiveSessionController(
            repository = repo,
            isOnlineProvider = { transport.isOnline },
            text = ruText,
            onTriggerBridgeReconnect = { reconnectTriggeredCount++ },
        )

        transport.handler = { verb, args ->
            when (verb) {
                "sessions list" -> BridgeCommandOutcome.Done(
                    "req-list",
                    """{"count":1,"waitingCount":0,"sessions":[{"id":"s-life","project":"canon","state":"running","waiting":false,"latestSequence":4}]}""",
                    "ok",
                )

                "session attach" -> {
                    val since = args["since-seq"]?.toLongOrNull() ?: 0L
                    val chunks = when (since) {
                        0L -> """{"seq":1,"timestampUtc":"2026-12-25T19:03:00Z","text":"before-lock\n"}"""
                        1L -> """{"seq":1,"timestampUtc":"2026-12-25T19:03:00Z","text":"before-lock\n"},{"seq":2,"timestampUtc":"2026-12-25T19:03:01Z","text":"while-locked\n"},{"seq":3,"timestampUtc":"2026-12-25T19:03:02Z","text":"after-unlock\n"}"""
                        3L -> ""
                        else -> throw AssertionError("Unexpected since-seq: $since")
                    }
                    BridgeCommandOutcome.Done(
                        "req-attach",
                        """{"id":"s-life","project":"canon","state":"running","waiting":false,"sinceSeq":$since,"oldestSequence":1,"latestSequence":3,"resyncRequired":false,"truncated":false,"chunks":[$chunks]}""",
                        "ok",
                    )
                }

                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }

        val job = repo.startObserving(this)
        runCurrent()
        assertTrue(repo.attachSession("s-life") is RemoteSessionOpResult.Success)
        controller.updateReplyDraft("s-life", "unsent reply")
        controller.setViewMode("s-life", SessionViewMode.RAW_TERMINAL)

        // Screen lock / background never stops PC session and keeps local draft and mode.
        controller.onAppBackgrounded()
        assertTrue(controller.state.value.wasBackgrounded)
        assertFalse(transport.recordedCalls.any { it.first == "session stop" })
        assertEquals("unsent reply", controller.state.value.forSession("s-life").replyDraft)
        assertEquals(SessionViewMode.RAW_TERMINAL, controller.state.value.forSession("s-life").viewMode)

        // Network drop while locked keeps non-blocking banner.
        transport.setConnection(ConnectionState.Offline(2_000L, OfflineReason.STREAM_DROPPED, "network drop"))
        runCurrent()
        val offlineBanner = SessionReconnectBannerResolver.resolve(
            syncStatus = repo.attachedSessions.value["s-life"]!!.syncStatus,
            isCatchingUpOnResume = false,
            connectionState = transport.connectionState.value,
            text = ruText,
        )
        assertEquals(ReconnectBannerKind.OFFLINE_DESKTOP_ALIVE, offlineBanner.kind)
        assertFalse(offlineBanner.isBlocking)
        assertTrue(offlineBanner.isProgressIndeterminate)

        // Resume while still offline triggers reconnect without blocking.
        controller.handleLifecycleResume()
        assertEquals(1, reconnectTriggeredCount)
        assertTrue(controller.state.value.forSession("s-life").isCatchingUpOnResume)
        val resumeBanner = SessionReconnectBannerResolver.resolve(
            syncStatus = SessionSyncStatus.LIVE,
            isCatchingUpOnResume = true,
            connectionState = ConnectionState.Connected(EndpointKind.WAN, "203.0.113.1", 8443, 3_000L),
            text = ruText,
        )
        assertEquals(ReconnectBannerKind.RECONNECTING_CATCH_UP, resumeBanner.kind)
        assertFalse(resumeBanner.isBlocking)

        // Restore connectivity and resume -> sinceSeq merges missed lines without duplicates.
        transport.setConnection(ConnectionState.Connected(EndpointKind.WAN, "203.0.113.1", 8443, 3_000L))
        runCurrent()
        controller.handleLifecycleResume()
        job.cancel()

        assertFalse(controller.state.value.wasBackgrounded)
        assertFalse(controller.state.value.forSession("s-life").isCatchingUpOnResume)
        assertFalse(transport.recordedCalls.any { it.first == "session stop" })

        val merged = repo.attachedSessions.value["s-life"]!!
        assertEquals(3L, merged.lastAppliedSeq)
        assertEquals(DesktopSessionState.RUNNING, merged.session.state)
        assertEquals(
            listOf("before-lock", "while-locked", "after-unlock"),
            merged.rawTerminal.lines.map { it.plainText },
        )
        assertEquals("unsent reply", controller.state.value.forSession("s-life").replyDraft)
        assertEquals(SessionViewMode.RAW_TERMINAL, controller.state.value.forSession("s-life").viewMode)
    }
}
