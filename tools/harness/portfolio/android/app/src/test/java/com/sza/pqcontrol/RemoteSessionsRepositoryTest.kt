package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.data.sessions.RemoteSessionsRepository
import com.sza.pqcontrol.data.sessions.RemoteSessionsTransport
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.sessions.DesktopSessionState
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.domain.sessions.ReconnectBannerKind
import com.sza.pqcontrol.domain.sessions.RemoteAgentRuntime
import com.sza.pqcontrol.domain.sessions.RemoteSessionLaunchRequest
import com.sza.pqcontrol.domain.sessions.RemoteSessionOpResult
import com.sza.pqcontrol.domain.sessions.RemoteSessionSpecialKey
import com.sza.pqcontrol.domain.sessions.RemoteSessionStopMode
import com.sza.pqcontrol.domain.sessions.RequiredGrantTier
import com.sza.pqcontrol.domain.sessions.SessionReconnectBannerResolver
import com.sza.pqcontrol.domain.sessions.SessionSyncStatus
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

private class FakeRemoteSessionsTransport : RemoteSessionsTransport {
    private val _connectionState = MutableStateFlow<ConnectionState>(
        ConnectionState.Connected(EndpointKind.LAN, "192.168.1.10", 8443, 1_000L),
    )
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()

    private val _streamEvents = MutableSharedFlow<WireStreamEvent>(extraBufferCapacity = 64)
    override val streamEvents: SharedFlow<WireStreamEvent> = _streamEvents.asSharedFlow()

    override val isOnline: Boolean
        get() = _connectionState.value is ConnectionState.Connected

    val recordedCalls = mutableListOf<Pair<String, Map<String, String>>>()
    var handler: (String, Map<String, String>) -> BridgeCommandOutcome = { verb, _ ->
        BridgeCommandOutcome.BridgeError("failed", 1, "Unhandled verb: $verb")
    }

    fun setConnection(state: ConnectionState) {
        _connectionState.value = state
    }

    fun emitStream(event: WireStreamEvent) {
        _streamEvents.tryEmit(event)
    }

    override suspend fun sendCommand(
        verb: String,
        args: Map<String, String>,
    ): BridgeCommandOutcome {
        recordedCalls.add(verb to args)
        if (!isOnline) {
            return BridgeCommandOutcome.Offline(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        }
        return handler(verb, args)
    }
}

class RemoteSessionsRepositoryTest {
    @Test
    fun listsSessionsWithWaitingForInputAmberPriorityAndLaunchesSelectiveSession() = runTest {
        val transport = FakeRemoteSessionsTransport()
        val repo = RemoteSessionsRepository(transport, text = XmlAppText("values-ru"), clockUtc = { "2026-12-25T18:10:00Z" })

        transport.handler = { verb, args ->
            when (verb) {
                "sessions list" -> BridgeCommandOutcome.Done(
                    "req-list",
                    """{"count":2,"waitingCount":1,"sessions":[
                        {"id":"s-run","project":"canon","ticket":"CANONR-1065","runtime":"claude","preset":"implement","title":"Running work","state":"running","waiting":false,"latestSequence":5,"updatedAtUtc":"2026-12-25T18:09:00Z"},
                        {"id":"s-wait","project":"fms","ticket":"FMS-100","runtime":"single-pass-robot","preset":"audit","title":"Needs answer","state":"running","waiting":true,"latestSequence":9,"updatedAtUtc":"2026-12-25T18:08:00Z"}
                    ]}""",
                    "ok",
                )

                "session launch" -> {
                    assertEquals("canon", args["project"])
                    assertEquals("gemini", args["runtime"])
                    assertEquals("CANONR-1066", args["ticket"])
                    assertEquals("implement", args["preset"])
                    assertEquals("Finish parser tests", args["prompt"])
                    BridgeCommandOutcome.Done(
                        "req-launch",
                        """{"id":"s-new","project":"canon","ticket":"CANONR-1066","runtime":"gemini","preset":"implement","title":"CANONR-1066","state":"starting","waiting":false,"latestSequence":0,"updatedAtUtc":"2026-12-25T18:10:00Z"}""",
                        "ok",
                    )
                }

                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }

        val listResult = repo.refreshSessions()
        assertTrue(listResult is RemoteSessionOpResult.Success)
        val ordered = (listResult as RemoteSessionOpResult.Success).data
        assertEquals(listOf("s-wait", "s-run"), ordered.map { it.sessionId })
        assertEquals(DesktopSessionState.WAITING_FOR_INPUT, ordered[0].state)
        assertTrue(ordered[0].state.isAmberWaiting)
        assertEquals(RemoteAgentRuntime.SINGLE_PASS_ROBOT, ordered[0].runtime)

        val invalid = repo.launchSession(
            RemoteSessionLaunchRequest(projectKey = "*", runtime = RemoteAgentRuntime.CODEX),
        )
        assertTrue(invalid is RemoteSessionOpResult.InvalidInput)

        val launch = repo.launchSession(
            RemoteSessionLaunchRequest(
                projectKey = "canon",
                runtime = RemoteAgentRuntime.GEMINI,
                workflowPreset = "implement",
                ticketId = "CANONR-1066",
                customPrompt = "Finish parser tests",
            ),
        )
        assertTrue(launch is RemoteSessionOpResult.Success)
        assertEquals("s-new", repo.activeSessionId.value)
        assertEquals(HighRiskGrantStatus.GRANTED, repo.highRiskGrantStatus.value)
    }

    @Test
    fun refusedAttachLeavesAttachingStateAndShowsTheReason() = runTest {
        val transport = FakeRemoteSessionsTransport()
        val repo = RemoteSessionsRepository(transport, text = XmlAppText("values-ru"), clockUtc = { "2026-12-27T00:00:00Z" })
        transport.handler = { verb, _ ->
            when (verb) {
                "session launch" -> BridgeCommandOutcome.Done(
                    "req-launch",
                    """{"id":"s-gone","project":"canon","runtime":"claude","state":"running"}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("busy", 11, "target-missing")
            }
        }
        repo.launchSession(
            RemoteSessionLaunchRequest(projectKey = "canon", runtime = RemoteAgentRuntime.CLAUDE),
        )

        assertTrue(repo.attachSession("s-gone") is RemoteSessionOpResult.Failed)

        val attached = repo.attachedSessions.value.getValue("s-gone")
        assertEquals(SessionSyncStatus.IDLE, attached.syncStatus)
        val banner = SessionReconnectBannerResolver.resolve(
            syncStatus = attached.syncStatus,
            isCatchingUpOnResume = false,
            connectionState = transport.connectionState.value,
            text = XmlAppText("values-ru"),
            lastErrorNotice = attached.lastErrorNotice,
        )
        assertEquals(ReconnectBannerKind.ATTACH_FAILED, banner.kind)
        assertFalse(banner.isProgressIndeterminate)
    }

    @Test
    fun tracksSinceSeqCursorDeduplicatesLiveEventsAndRecoversGapsWithoutDuplication() = runTest {
        val transport = FakeRemoteSessionsTransport()
        val repo = RemoteSessionsRepository(transport, text = XmlAppText("values-ru"), clockUtc = { "2026-12-25T18:11:00Z" })

        transport.handler = { verb, args ->
            if (verb == "session attach") {
                val since = args["since-seq"]?.toLongOrNull() ?: 0L
                val all = listOf(
                    1L to "alpha\n",
                    2L to "beta\n",
                    3L to "gamma\n",
                    4L to "delta\n",
                )
                val filtered = all.filter { it.first > since }
                val chunksJson = filtered.joinToString(",") { (s, t) ->
                    """{"seq":$s,"timestampUtc":"2026-12-25T18:11:00Z","text":${'"'}${t.replace("\n", "\\n")}${'"'}}"""
                }
                BridgeCommandOutcome.Done(
                    "req-attach-$since",
                    """{"id":"s-1","project":"canon","state":"running","waiting":false,"sinceSeq":$since,"oldestSequence":1,"latestSequence":4,"resyncRequired":false,"truncated":false,"chunks":[$chunksJson]}""",
                    "ok",
                )
            } else {
                BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }

        val initial = repo.attachSession("s-1")
        assertTrue(initial is RemoteSessionOpResult.Success)
        assertEquals(4L, repo.attachedSessions.value["s-1"]?.lastAppliedSeq)

        val job = repo.startObserving(this)
        runCurrent()

        // Duplicate event at seq 3-4 must be ignored cleanly.
        transport.emitStream(
            WireStreamEvent(
                seq = 10L,
                topic = "terminal",
                eventType = "terminal.output",
                entityId = "s-1",
                dataJson = """{"sessionId":"s-1","firstSequence":3,"lastSequence":4,"chunkCount":2,"byteCount":11,"text":"gamma\ndelta\n"}""",
            ),
        )
        // Contiguous event at seq 5 appends directly.
        transport.emitStream(
            WireStreamEvent(
                seq = 11L,
                topic = "terminal",
                eventType = "terminal.output",
                entityId = "s-1",
                dataJson = """{"sessionId":"s-1","firstSequence":5,"lastSequence":5,"chunkCount":1,"byteCount":8,"text":"epsilon\n"}""",
            ),
        )
        runCurrent()

        val afterLive = repo.attachedSessions.value["s-1"]!!
        assertEquals(5L, afterLive.lastAppliedSeq)
        assertEquals(listOf("alpha", "beta", "gamma", "delta", "epsilon"), afterLive.rawTerminal.lines.map { it.plainText })

        // Gap event (seq 7-8 skipping 6) triggers since-seq=5 catch-up.
        transport.handler = { verb, args ->
            if (verb == "session attach") {
                assertEquals("5", args["since-seq"])
                BridgeCommandOutcome.Done(
                    "req-gap",
                    """{"id":"s-1","project":"canon","state":"running","waiting":false,"sinceSeq":5,"oldestSequence":1,"latestSequence":8,"resyncRequired":false,"truncated":false,"chunks":[
                        {"seq":6,"timestampUtc":"2026-12-25T18:11:05Z","text":"zeta\n"},
                        {"seq":7,"timestampUtc":"2026-12-25T18:11:06Z","text":"eta\n"},
                        {"seq":8,"timestampUtc":"2026-12-25T18:11:07Z","text":"theta\n"}
                    ]}""",
                    "ok",
                )
            } else {
                BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }
        transport.emitStream(
            WireStreamEvent(
                seq = 12L,
                topic = "terminal",
                eventType = "terminal.output",
                entityId = "s-1",
                dataJson = """{"sessionId":"s-1","firstSequence":7,"lastSequence":8,"chunkCount":2,"byteCount":10,"text":"eta\ntheta\n"}""",
            ),
        )
        runCurrent()
        job.cancel()

        val afterGap = repo.attachedSessions.value["s-1"]!!
        assertEquals(8L, afterGap.lastAppliedSeq)
        assertEquals(
            listOf("alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta"),
            afterGap.rawTerminal.lines.map { it.plainText },
        )
    }

    @Test
    fun preservesDesktopSessionsAcrossOfflineDropsAndReplaysMissedOutputOnReconnect() = runTest {
        val transport = FakeRemoteSessionsTransport()
        val repo = RemoteSessionsRepository(transport, text = XmlAppText("values-ru"), clockUtc = { "2026-12-25T18:12:00Z" })

        transport.handler = { verb, args ->
            when (verb) {
                "sessions list" -> BridgeCommandOutcome.Done(
                    "req-list",
                    """{"count":1,"waitingCount":0,"sessions":[{"id":"s-live","project":"canon","state":"running","waiting":false,"latestSequence":4}]}""",
                    "ok",
                )

                "session attach" -> {
                    val since = args["since-seq"]?.toLongOrNull() ?: 0L
                    val body = if (since == 0L) {
                        """{"seq":1,"timestampUtc":"2026-12-25T18:12:00Z","text":"start\n"},{"seq":2,"timestampUtc":"2026-12-25T18:12:01Z","text":"working\n"}"""
                    } else {
                        assertEquals(2L, since)
                        """{"seq":2,"timestampUtc":"2026-12-25T18:12:01Z","text":"working\n"},{"seq":3,"timestampUtc":"2026-12-25T18:12:02Z","text":"done-while-locked\n"}"""
                    }
                    BridgeCommandOutcome.Done(
                        "req-attach",
                        """{"id":"s-live","project":"canon","state":"running","waiting":false,"sinceSeq":$since,"oldestSequence":1,"latestSequence":3,"resyncRequired":false,"truncated":false,"chunks":[$body]}""",
                        "ok",
                    )
                }

                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected")
            }
        }

        val job = repo.startObserving(this)
        runCurrent()
        assertTrue(repo.attachSession("s-live") is RemoteSessionOpResult.Success)
        assertEquals(2L, repo.attachedSessions.value["s-live"]?.lastAppliedSeq)

        // Detaching local view and dropping Wi-Fi/cellular must NEVER call session stop.
        repo.detachLocalView("s-live")
        transport.setConnection(ConnectionState.Offline(2_000L, OfflineReason.STREAM_DROPPED, "network drop"))
        runCurrent()
        assertEquals(SessionSyncStatus.OFFLINE_DESKTOP_ALIVE, repo.attachedSessions.value["s-live"]?.syncStatus)
        assertFalse(transport.recordedCalls.any { it.first == "session stop" })

        // Reconnect replays missed output without duplicating seq 2.
        transport.setConnection(ConnectionState.Connected(EndpointKind.WAN, "203.0.113.1", 8443, 3_000L))
        runCurrent()
        job.cancel()

        val replayed = repo.attachedSessions.value["s-live"]!!
        assertEquals(SessionSyncStatus.LIVE, replayed.syncStatus)
        assertEquals(3L, replayed.lastAppliedSeq)
        assertEquals(
            listOf("start", "working", "done-while-locked"),
            replayed.rawTerminal.lines.map { it.plainText },
        )
    }

    @Test
    fun dispatchesSessionInputSpecialKeysAndStopModesWithWildcardGuard() = runTest {
        val transport = FakeRemoteSessionsTransport()
        val repo = RemoteSessionsRepository(transport, text = XmlAppText("values-ru"))

        transport.handler = { _, _ -> BridgeCommandOutcome.Done("req-ok", "{}", "ok") }

        assertTrue(repo.sendInput("s-1", text = "continue") is RemoteSessionOpResult.Success)
        assertTrue(repo.sendInput("s-1", specialKey = RemoteSessionSpecialKey.CTRL_C) is RemoteSessionOpResult.Success)
        assertTrue(repo.stopSession("s-1", RemoteSessionStopMode.GRACEFUL) is RemoteSessionOpResult.Success)
        assertTrue(repo.stopSession("*") is RemoteSessionOpResult.InvalidInput)
        assertTrue(repo.stopSession("all") is RemoteSessionOpResult.InvalidInput)
        assertTrue(repo.sendInput("s-1") is RemoteSessionOpResult.InvalidInput)

        assertEquals("session input" to mapOf("session" to "s-1", "text" to "continue"), transport.recordedCalls[0])
        assertEquals("session input" to mapOf("session" to "s-1", "key" to "ctrl-c"), transport.recordedCalls[1])
        assertEquals("session stop" to mapOf("session" to "s-1", "mode" to "graceful"), transport.recordedCalls[2])
        assertEquals(3, transport.recordedCalls.size)
    }

    @Test
    fun maps403AndHighRiskGrantRefusalsWithoutRetryOrSelfWidening() = runTest {
        val transport = FakeRemoteSessionsTransport()
        val repo = RemoteSessionsRepository(transport, text = XmlAppText("values-ru"))

        transport.handler = { _, _ ->
            BridgeCommandOutcome.MissingGrant("session launch", "high-risk-grant-required", 403)
        }
        val deniedLaunch = repo.launchSession(
            RemoteSessionLaunchRequest("canon", RemoteAgentRuntime.CLAUDE),
        )
        assertTrue(deniedLaunch is RemoteSessionOpResult.HighRiskGrantRequired)
        val refusal = (deniedLaunch as RemoteSessionOpResult.HighRiskGrantRequired).refusal
        assertEquals(403, refusal.httpEquivalentCode)
        assertEquals(RequiredGrantTier.HIGH_RISK, refusal.requiredTier)
        assertFalse(refusal.canSelfWiden)
        assertTrue(refusal.requiresPcGrant)
        assertEquals(HighRiskGrantStatus.MISSING_GRANT, repo.highRiskGrantStatus.value)
        assertEquals(1, transport.recordedCalls.size)

        // Also map BridgeError exitCode 12 / not-permitted responses as 403 refusal without retrying.
        transport.handler = { _, _ ->
            BridgeCommandOutcome.BridgeError("not-permitted", 12, "no-grant")
        }
        val deniedStop = repo.stopSession("s-1", RemoteSessionStopMode.INTERRUPT)
        assertTrue(deniedStop is RemoteSessionOpResult.HighRiskGrantRequired)
        assertEquals(2, transport.recordedCalls.size)

        // Revoked device maps to AuthRejected cleanly.
        transport.handler = { _, _ ->
            BridgeCommandOutcome.AuthRejected(AuthRejectionKind.REVOKED_DEVICE, "device-revoked", 401)
        }
        val revoked = repo.sendInput("s-1", text = "hi")
        assertTrue(revoked is RemoteSessionOpResult.AuthRejected)
        assertEquals(HighRiskGrantStatus.AUTH_REJECTED, repo.highRiskGrantStatus.value)
        assertEquals(3, transport.recordedCalls.size)
        assertFalse(transport.recordedCalls.any { it.first.startsWith("setup") })
    }
}
