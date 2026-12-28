package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.data.sessions.RemoteSessionsRepository
import com.sza.pqcontrol.data.sessions.RemoteSessionsTransport
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.sessions.AdaptiveSessionsLayoutResolver
import com.sza.pqcontrol.domain.sessions.DesktopSessionState
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.domain.sessions.LiveDesktopSession
import com.sza.pqcontrol.domain.sessions.LiveDesktopSessionsProjector
import com.sza.pqcontrol.domain.sessions.LiveSessionsFilter
import com.sza.pqcontrol.domain.sessions.MAX_LAUNCH_PROMPT_CHARS
import com.sza.pqcontrol.domain.sessions.RemoteAgentRuntime
import com.sza.pqcontrol.domain.sessions.RemoteSessionOpResult
import com.sza.pqcontrol.domain.sessions.SessionAccessGate
import com.sza.pqcontrol.domain.sessions.SessionAccessGateResolver
import com.sza.pqcontrol.domain.sessions.SessionLauncherController
import com.sza.pqcontrol.domain.sessions.SessionLauncherDraft
import com.sza.pqcontrol.domain.sessions.SessionWorkflowPreset
import com.sza.pqcontrol.domain.sessions.SessionsPaneMode
import com.sza.pqcontrol.domain.sessions.isInlineVoiceDictationAvailable
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineDictationTarget
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.UnavailableInlineVoiceDictationSeam
import com.sza.pqcontrol.ui.shell.RemoteSessionsSeam
import com.sza.pqcontrol.ui.shell.VoiceCaptureSeam
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class FakeSessionsLauncherTransport : RemoteSessionsTransport {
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

class SessionLauncherAndDeckUiTest {
    private val ruText = XmlAppText("values-ru")

    @Test
    fun validatesLauncherDraftAndBuildsPayloadsForAllFiveRuntimesAndPresets() {
        val emptyProject = SessionLauncherDraft(projectKey = " ")
        assertNotNull(emptyProject.validate(ruText))

        val wildcardProject = SessionLauncherDraft(projectKey = "*")
        assertNotNull(wildcardProject.validate(ruText))

        val unsafeTicket = SessionLauncherDraft(projectKey = "canon", ticketId = "../bad")
        assertNotNull(unsafeTicket.validate(ruText))

        val customWithoutPrompt = SessionLauncherDraft(
            projectKey = "canon",
            selectedPreset = SessionWorkflowPreset.CUSTOM,
            customPrompt = "   ",
        )
        assertNotNull(customWithoutPrompt.validate(ruText))

        val oversizedPrompt = SessionLauncherDraft(
            projectKey = "canon",
            selectedPreset = SessionWorkflowPreset.CUSTOM,
            customPrompt = "a".repeat(MAX_LAUNCH_PROMPT_CHARS + 1),
        )
        assertNotNull(oversizedPrompt.validate(ruText))

        val expectedRuntimes = listOf(
            RemoteAgentRuntime.CLAUDE to "claude",
            RemoteAgentRuntime.CODEX to "codex",
            RemoteAgentRuntime.GEMINI to "gemini",
            RemoteAgentRuntime.ANTIGRAVITY to "antigravity",
            RemoteAgentRuntime.SINGLE_PASS_ROBOT to "single-pass-robot",
        )
        for ((runtime, wireName) in expectedRuntimes) {
            val draft = SessionLauncherDraft(
                projectKey = " canon ",
                ticketId = " CANONR-1067 ",
                selectedRuntime = runtime,
                selectedPreset = SessionWorkflowPreset.IMPLEMENT,
                customPrompt = " Run checks ",
            )
            assertNull(draft.validate(ruText))
            val args = draft.toLaunchRequest().toWireArgs()
            assertEquals("canon", args["project"])
            assertEquals("CANONR-1067", args["ticket"])
            assertEquals(wireName, args["runtime"])
            assertEquals("implement", args["preset"])
            assertEquals("Run checks", args["prompt"])
        }

        val customValid = SessionLauncherDraft(
            projectKey = "canon",
            selectedRuntime = RemoteAgentRuntime.GEMINI,
            selectedPreset = SessionWorkflowPreset.CUSTOM,
            customPrompt = "Inspect tests",
        )
        assertNull(customValid.validate(ruText))
        val customArgs = customValid.toLaunchRequest().toWireArgs()
        assertFalse(customArgs.containsKey("preset"))
        assertEquals("Inspect tests", customArgs["prompt"])
    }

    @Test
    fun sortsWaitingForInputAmberFirstFiltersAndFormatsElapsedTime() {
        val nowMs = 1_766_686_800_000L // 2026-12-25T18:20:00Z approx
        val waitTs = java.time.Instant.ofEpochMilli(nowMs - 125_000L).toString()
        val runTs = java.time.Instant.ofEpochMilli(nowMs - 4_000_000L).toString()
        val doneTs = java.time.Instant.ofEpochMilli(nowMs - 90_000_000L).toString()

        val sessions = listOf(
            LiveDesktopSession(
                sessionId = "s-run",
                projectKey = "canon",
                ticketId = "CANONR-1065",
                runtime = RemoteAgentRuntime.CLAUDE,
                workflowPreset = "implement",
                title = "Running implementation",
                state = DesktopSessionState.RUNNING,
                updatedAtUtc = runTs,
            ),
            LiveDesktopSession(
                sessionId = "s-wait",
                projectKey = "fms",
                ticketId = "FMS-42",
                runtime = RemoteAgentRuntime.SINGLE_PASS_ROBOT,
                workflowPreset = "spec-to-audit",
                title = "Awaiting answer",
                state = DesktopSessionState.WAITING_FOR_INPUT,
                isWaitingForInput = true,
                updatedAtUtc = waitTs,
            ),
            LiveDesktopSession(
                sessionId = "s-done",
                projectKey = "canon",
                ticketId = "CANONR-1066",
                runtime = RemoteAgentRuntime.GEMINI,
                workflowPreset = "audit",
                title = "Finished session",
                state = DesktopSessionState.EXITED,
                updatedAtUtc = doneTs,
            ),
        )

        val allActive = LiveDesktopSessionsProjector.project(
            sessions = sessions,
            filter = LiveSessionsFilter.ALL,
            projectFilterKey = null,
            searchQuery = "",
            nowEpochMs = nowMs,
            isOnline = true,
            text = ruText,
        )
        assertEquals(listOf("s-wait", "s-run"), allActive.map { it.session.sessionId })
        assertTrue(allActive[0].isWaitingForInput)
        assertEquals(ruText.get(R.string.sessions_status_waiting), allActive[0].statusBadgeText)
        assertTrue(allActive[0].accessibleStatusCue.contains(ruText.get(R.string.sessions_status_waiting)))
        assertEquals(ruText.get(R.string.session_runtime_single_pass_robot), allActive[0].runtimeLabel)
        assertEquals(ruText.get(R.string.session_preset_spec_to_audit), allActive[0].presetLabel)
        assertEquals(ruText.get(R.string.sessions_elapsed_minutes, 2L), allActive[0].elapsedLabel)
        assertEquals(ruText.get(R.string.sessions_elapsed_hours_minutes, 1L, 6L), allActive[1].elapsedLabel)

        val waitingOnly = LiveDesktopSessionsProjector.project(
            sessions = sessions,
            filter = LiveSessionsFilter.WAITING_ONLY,
            projectFilterKey = null,
            searchQuery = "",
            nowEpochMs = nowMs,
            isOnline = true,
            text = ruText,
        )
        assertEquals(listOf("s-wait"), waitingOnly.map { it.session.sessionId })

        val currentProject = LiveDesktopSessionsProjector.project(
            sessions = sessions,
            filter = LiveSessionsFilter.CURRENT_PROJECT,
            projectFilterKey = "canon",
            searchQuery = "",
            nowEpochMs = nowMs,
            isOnline = true,
            text = ruText,
        )
        assertEquals(listOf("s-run"), currentProject.map { it.session.sessionId })

        val includeFinished = LiveDesktopSessionsProjector.project(
            sessions = sessions,
            filter = LiveSessionsFilter.INCLUDE_FINISHED,
            projectFilterKey = null,
            searchQuery = "audit",
            nowEpochMs = nowMs,
            isOnline = true,
            text = ruText,
        )
        assertEquals(listOf("s-wait", "s-done"), includeFinished.map { it.session.sessionId })
        assertEquals(ruText.get(R.string.sessions_elapsed_days_hours, 1L, 1L), includeFinished[1].elapsedLabel)
        assertEquals(1, LiveDesktopSessionsProjector.waitingCount(sessions))
        assertEquals(2, LiveDesktopSessionsProjector.activeCount(sessions))
    }

    @Test
    fun gatesOfflineAndMissingHighRiskGrantWithoutSelfWideningOrRetries() = runTest {
        val transport = FakeSessionsLauncherTransport()
        val repo = RemoteSessionsRepository(transport, text = ruText)
        val controller = SessionLauncherController(
            repository = repo,
            isOnlineProvider = { transport.isOnline },
            text = ruText,
        )

        transport.handler = { verb, _ ->
            when (verb) {
                "session launch" -> BridgeCommandOutcome.MissingGrant(
                    verb = "session launch",
                    reason = "high-risk-grant-required",
                    httpEquivalentCode = 403,
                )
                else -> BridgeCommandOutcome.Done(
                    "req-attach",
                    """{"id":"s-1","project":"canon","state":"running","chunks":[]}""",
                    "ok",
                )
            }
        }

        controller.openLauncher(projectKey = "canon", ticketId = "CANONR-1067")
        val denied = controller.submitLaunch()
        assertTrue(denied is RemoteSessionOpResult.HighRiskGrantRequired)
        val refusal = (denied as RemoteSessionOpResult.HighRiskGrantRequired).refusal
        assertFalse(refusal.canSelfWiden)
        assertEquals(1, transport.recordedCalls.count { it.first == "session launch" })

        val grantGate = SessionAccessGateResolver.resolve(
            connectionState = transport.connectionState.value,
            highRiskGrantStatus = controller.state.value.highRiskGrantStatus,
            lastHighRiskRefusal = controller.state.value.lastHighRiskRefusal,
            text = ruText,
        )
        assertTrue(grantGate is SessionAccessGate.MissingHighRiskGrant)
        val missingGate = grantGate as SessionAccessGate.MissingHighRiskGrant
        assertFalse(missingGate.refusal.canSelfWiden)
        assertEquals(4, missingGate.guidanceSteps.size)
        assertNotNull(controller.state.value.launcherDraft)

        transport.setConnection(
            ConnectionState.Offline(
                lastUpdatedAtEpochMs = 500L,
                reason = OfflineReason.NO_NETWORK,
                detail = "No route to PC",
            ),
        )
        val offlineGate = SessionAccessGateResolver.resolve(
            connectionState = transport.connectionState.value,
            highRiskGrantStatus = HighRiskGrantStatus.UNKNOWN,
            lastHighRiskRefusal = null,
            text = ruText,
        )
        assertTrue(offlineGate is SessionAccessGate.Offline)
        assertTrue((offlineGate as SessionAccessGate.Offline).desktopSessionsPreserved)

        val offlineLaunch = controller.submitLaunch()
        assertTrue(offlineLaunch is RemoteSessionOpResult.Offline)
        assertTrue((offlineLaunch as RemoteSessionOpResult.Offline).desktopSessionPreserved)
        assertEquals(1, transport.recordedCalls.count { it.first == "session launch" })

        val authGate = SessionAccessGateResolver.resolve(
            connectionState = ConnectionState.AuthRejected(
                kind = AuthRejectionKind.REVOKED_DEVICE,
                reason = "Revoked",
                lastUpdatedAtEpochMs = 500L,
            ),
            highRiskGrantStatus = HighRiskGrantStatus.AUTH_REJECTED,
            lastHighRiskRefusal = null,
            text = ruText,
        )
        assertTrue(authGate is SessionAccessGate.AuthRejected)
    }

    @Test
    fun wiresInlineVoiceDictationSeamHidesWhenUnavailableAndResolvesAdaptiveLayout() = runTest {
        val transport = FakeSessionsLauncherTransport()
        val repo = RemoteSessionsRepository(transport, text = ruText)
        var openedSessionId: String? = null
        val controller = SessionLauncherController(
            repository = repo,
            isOnlineProvider = { transport.isOnline },
            text = ruText,
            onAttachedSessionOpened = { openedSessionId = it },
        )

        assertFalse(isInlineVoiceDictationAvailable(null, null))
        assertFalse(isInlineVoiceDictationAvailable(null, UnavailableInlineVoiceDictationSeam))

        val voiceWithoutInline = object : VoiceCaptureSeam {
            override val isAvailable: Boolean = true
            override fun openVoiceCapture(preselectedProject: String?) = Unit
        }
        assertFalse(isInlineVoiceDictationAvailable(voiceWithoutInline, null))

        controller.openLauncher(projectKey = "canon", ticketId = "CANONR-1067")
        assertEquals(SessionWorkflowPreset.SPEC_TO_AUDIT, controller.state.value.launcherDraft?.selectedPreset)
        assertFalse(controller.invokeInlineVoiceDictation(voiceWithoutInline, UnavailableInlineVoiceDictationSeam))

        var capturedTarget: InlineDictationTarget? = null
        val fakeInlineSeam = object : InlineVoiceDictationSeam {
            override val isAvailable: Boolean = true
            override fun startDictation(
                request: InlineDictationRequest,
                onResult: (InlineDictationResult) -> Unit,
            ) {
                capturedTarget = request.target
                onResult(InlineDictationResult.Transcript("verify amber waiting badge"))
            }
        }
        assertTrue(isInlineVoiceDictationAvailable(null, fakeInlineSeam))
        controller.updateCustomPrompt("Launch session and")
        assertTrue(controller.invokeInlineVoiceDictation(null, fakeInlineSeam))
        assertEquals(InlineDictationTarget.SESSION_LAUNCH_PROMPT, capturedTarget)
        assertEquals(
            "Launch session and verify amber waiting badge",
            controller.state.value.launcherDraft?.customPrompt,
        )

        val fallbackVoiceSeam = object : VoiceCaptureSeam {
            override val isAvailable: Boolean = true
            override val supportsInlineDictation: Boolean = true
            override fun openVoiceCapture(preselectedProject: String?) = Unit
            override fun dictateInlinePrompt(
                projectKey: String?,
                ticketId: String?,
                existingText: String,
                onTranscript: (String) -> Unit,
            ) {
                onTranscript("include tablet check")
            }
        }
        assertTrue(isInlineVoiceDictationAvailable(fallbackVoiceSeam, null))
        assertTrue(controller.invokeInlineVoiceDictation(fallbackVoiceSeam, null))
        assertEquals(
            "Launch session and verify amber waiting badge include tablet check",
            controller.state.value.launcherDraft?.customPrompt,
        )

        val launchedCalls = mutableListOf<String>()
        val seam = object : RemoteSessionsSeam {
            override val isAvailable: Boolean = true
            override fun openProjectSessions(projectKey: String) {
                launchedCalls.add("list:$projectKey")
            }
        }
        seam.openSessionLauncher("canon", "CANONR-1067")
        seam.openLiveSessions("canon")
        seam.attachToSession("s-7", "canon")
        assertEquals(listOf("list:canon", "list:canon", "list:canon"), launchedCalls)

        assertEquals(SessionsPaneMode.TWO_PANE, AdaptiveSessionsLayoutResolver.resolve(WindowWidthBucket.EXPANDED))
        assertEquals(SessionsPaneMode.STACKED_LIST, AdaptiveSessionsLayoutResolver.resolve(WindowWidthBucket.MEDIUM))
        assertEquals(SessionsPaneMode.STACKED_LIST, AdaptiveSessionsLayoutResolver.resolve(WindowWidthBucket.COMPACT))

        transport.handler = { verb, _ ->
            when (verb) {
                "session launch" -> BridgeCommandOutcome.Done(
                    "req-l",
                    """{"id":"s-live","project":"canon","ticket":"CANONR-1067","runtime":"claude","preset":"spec-to-audit","state":"starting","waiting":false}""",
                    "ok",
                )
                "session attach" -> BridgeCommandOutcome.Done(
                    "req-a",
                    """{"id":"s-live","project":"canon","ticket":"CANONR-1067","runtime":"claude","preset":"spec-to-audit","state":"running","chunks":[]}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.Done("req-x", """{"sessions":[]}""", "ok")
            }
        }
        val launchResult = controller.submitLaunch()
        assertTrue(launchResult is RemoteSessionOpResult.Success)
        assertEquals("s-live", openedSessionId)
        assertNull(controller.state.value.launcherDraft)
        assertTrue(controller.state.value.isOpen)

        controller.detachLocalSessionView()
        assertNull(controller.state.value.activeAttachedSessionId)
        assertFalse(transport.recordedCalls.any { it.first == "session stop" })
    }

    @Test
    fun parseUtcEpochMsAcceptsUtcAndOffsetTimestamps() {
        val expectedMs = 1_798_316_119_668L
        listOf(
            "2026-12-26T20:15:19.6686991Z",
            "2026-12-26T20:15:19.6686991+00:00",
            "2026-12-26T23:15:19.6686991+03:00",
            "2026-12-26T15:45:19.6686991-04:30",
        ).forEach { raw ->
            assertEquals(raw, expectedMs, LiveDesktopSessionsProjector.parseUtcEpochMs(raw))
        }
        assertEquals(null, LiveDesktopSessionsProjector.parseUtcEpochMs("not-a-time"))
    }
}
