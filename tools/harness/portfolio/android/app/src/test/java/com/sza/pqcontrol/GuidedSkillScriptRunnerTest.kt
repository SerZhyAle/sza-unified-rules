package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.data.runner.SkillScriptRunnerRepository
import com.sza.pqcontrol.data.runner.SkillScriptRunnerTransport
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.DoubleConfirmationProof
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.runner.GuidedRunnerCatalogProjector
import com.sza.pqcontrol.domain.runner.MAX_RUN_OUTPUT_LINES
import com.sza.pqcontrol.domain.runner.RUNNER_VERB_SCRIPTS_LIST
import com.sza.pqcontrol.domain.runner.RUNNER_VERB_SCRIPT_RUN
import com.sza.pqcontrol.domain.runner.RUNNER_VERB_SKILLS_LIST
import com.sza.pqcontrol.domain.runner.RUNNER_VERB_SKILL_RUN
import com.sza.pqcontrol.domain.runner.RunnerAccessGate
import com.sza.pqcontrol.domain.runner.RunnerAccessGateResolver
import com.sza.pqcontrol.domain.runner.RunnerDoubleConfirmStep
import com.sza.pqcontrol.domain.runner.RunnerEntryKind
import com.sza.pqcontrol.domain.runner.RunnerExecutionStatus
import com.sza.pqcontrol.domain.runner.RunnerFilter
import com.sza.pqcontrol.domain.runner.RunnerImpactLevel
import com.sza.pqcontrol.domain.runner.RunnerParameterKind
import com.sza.pqcontrol.domain.runner.RunnerParameterSchema
import com.sza.pqcontrol.domain.runner.RunnerSafetyVerdict
import com.sza.pqcontrol.domain.runner.SkillOrScriptCatalogItem
import com.sza.pqcontrol.domain.runner.SkillScriptCatalogSnapshot
import com.sza.pqcontrol.domain.runner.SkillScriptRunnerController
import com.sza.pqcontrol.domain.runner.SkillScriptSafetyPolicy
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.domain.sessions.RemoteSessionOpResult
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

class GuidedSkillScriptRunnerTest {
    private val ruText = XmlAppText("values-ru")

    private data class RecordedCall(
        val verb: String,
        val args: Map<String, String>,
        val doubleConfirmation: DoubleConfirmationProof?,
    )

    private class FakeRunnerTransport(
        var online: Boolean = true,
    ) : SkillScriptRunnerTransport {
        val connectionFlow = MutableStateFlow<ConnectionState>(
            if (online) {
                ConnectionState.Connected(EndpointKind.LAN, "192.168.1.10", 8443, 1_000L)
            } else {
                ConnectionState.Offline(1_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "Bridge offline")
            },
        )
        private val eventsFlow = MutableSharedFlow<WireStreamEvent>(extraBufferCapacity = 32)
        val recordedCalls = mutableListOf<RecordedCall>()
        var handler: (String, Map<String, String>, DoubleConfirmationProof?) -> BridgeCommandOutcome =
            { verb, _, _ -> BridgeCommandOutcome.Done("req-1", "{}", "ok") }

        override val connectionState: StateFlow<ConnectionState> = connectionFlow.asStateFlow()
        override val streamEvents: SharedFlow<WireStreamEvent> = eventsFlow.asSharedFlow()
        override val isOnline: Boolean
            get() = online

        override suspend fun sendCommand(
            verb: String,
            args: Map<String, String>,
            doubleConfirmation: DoubleConfirmationProof?,
        ): BridgeCommandOutcome {
            recordedCalls.add(RecordedCall(verb, args, doubleConfirmation))
            return handler(verb, args, doubleConfirmation)
        }
    }

    private val sampleSkillsJson = """
        {
          "allowRawShellRemote": false,
          "skills": [
            {
              "id": "spec-to-audit",
              "displayName": "Spec to Audit",
              "description": "Run lifecycle check on a ticket",
              "category": "Workflow",
              "parameters": [
                { "name": "project", "label": "Project", "kind": "project", "required": true },
                { "name": "ticket", "label": "Ticket", "kind": "ticket", "required": true },
                { "name": "mode", "label": "Mode", "kind": "enum", "required": true, "options": ["fast", "full"], "default": "fast" },
                { "name": "dryRun", "label": "Dry run", "kind": "boolean", "default": "true" },
                { "name": "limit", "label": "Limit", "kind": "integer", "default": "10" }
              ]
            },
            {
              "id": "cleanup-reset",
              "displayName": "Cleanup Reset",
              "description": "Reset scratch artifacts",
              "category": "Maintenance",
              "highImpact": true
            }
          ]
        }
    """.trimIndent()

    private val sampleScriptsJson = """
        {
          "scripts": [
            {
              "id": "fast-check",
              "displayName": "Fast Check Script",
              "description": "Run project fast verification preset",
              "category": "Check",
              "project": "canon",
              "requiresPcConfirm": true,
              "parameters": [
                { "name": "profile", "label": "Profile", "kind": "string", "default": "default" }
              ]
            }
          ]
        }
    """.trimIndent()

    @Test
    fun parsesSkillsAndScriptsCatalogGroupsAndFiltersCleanly() = runTest {
        val transport = FakeRunnerTransport(online = true)
        transport.handler = { verb, _, _ ->
            when (verb) {
                RUNNER_VERB_SKILLS_LIST -> BridgeCommandOutcome.Done("r1", sampleSkillsJson, "ok")
                RUNNER_VERB_SCRIPTS_LIST -> BridgeCommandOutcome.Done("r2", sampleScriptsJson, "ok")
                else -> BridgeCommandOutcome.BridgeError("unknown-verb", 10, "unexpected")
            }
        }
        val repo = SkillScriptRunnerRepository(transport, text = ruText)
        val result = repo.refreshCatalog()
        assertTrue(result is RemoteSessionOpResult.Success)
        val snapshot = (result as RemoteSessionOpResult.Success).data
        assertEquals(2, snapshot.skills.size)
        assertEquals(1, snapshot.scripts.size)
        assertFalse(snapshot.allowRawShellRemote)

        val specSkill = snapshot.skills.first { it.id == "spec-to-audit" }
        assertEquals(5, specSkill.parameters.size)
        assertEquals(RunnerParameterKind.PROJECT, specSkill.parameters[0].kind)
        assertEquals(RunnerParameterKind.ENUM, specSkill.parameters[2].kind)
        assertTrue(snapshot.skills.first { it.id == "cleanup-reset" }.requiresDoubleConfirmation)
        assertTrue(snapshot.scripts.first { it.id == "fast-check" }.requiresPcConfirm)

        val skillsOnly = GuidedRunnerCatalogProjector.filterAndGroup(snapshot, RunnerFilter.SKILLS_ONLY, null, "")
        assertEquals(2, skillsOnly.safeSkills.size)
        assertEquals(0, skillsOnly.projectScripts.size)

        val scriptsOnly = GuidedRunnerCatalogProjector.filterAndGroup(snapshot, RunnerFilter.SCRIPTS_ONLY, null, "")
        assertEquals(0, scriptsOnly.safeSkills.size)
        assertEquals(1, scriptsOnly.projectScripts.size)

        val searched = GuidedRunnerCatalogProjector.filterAndGroup(snapshot, RunnerFilter.ALL, null, "fast check")
        assertEquals(0, searched.safeSkills.size)
        assertEquals(1, searched.projectScripts.size)

        transport.handler = { verb, _, _ ->
            if (verb == RUNNER_VERB_SKILLS_LIST) {
                BridgeCommandOutcome.Done("r3", "{not-json", "ok")
            } else {
                BridgeCommandOutcome.Done("r4", sampleScriptsJson, "ok")
            }
        }
        val badResult = repo.refreshCatalog()
        assertTrue(badResult is RemoteSessionOpResult.Failed)
        // Previous valid catalog remains intact after malformed refresh.
        assertEquals(2, repo.catalog.value.skills.size)
    }

    @Test
    fun validatesTypedParametersAndSerializesParamsJson() {
        val item = SkillOrScriptCatalogItem(
            id = "spec-to-audit",
            kind = RunnerEntryKind.SAFE_SKILL,
            displayName = "Spec to Audit",
            parameters = listOf(
                RunnerParameterSchema("project", "Project", RunnerParameterKind.PROJECT, required = true),
                RunnerParameterSchema("ticket", "Ticket", RunnerParameterKind.TICKET, required = true),
                RunnerParameterSchema("mode", "Mode", RunnerParameterKind.ENUM, required = true, options = listOf("fast", "full")),
                RunnerParameterSchema("dryRun", "Dry run", RunnerParameterKind.BOOLEAN),
                RunnerParameterSchema("limit", "Limit", RunnerParameterKind.INTEGER),
                RunnerParameterSchema("note", "Note", RunnerParameterKind.STRING),
            ),
        )

        assertNotNull(SkillScriptSafetyPolicy.validateParameters(item, "*", "CANONR-1", mapOf("mode" to "fast"), ruText))
        assertNotNull(SkillScriptSafetyPolicy.validateParameters(item, "../etc", "CANONR-1", mapOf("mode" to "fast"), ruText))
        assertNotNull(SkillScriptSafetyPolicy.validateParameters(item, "canon", "CANONR-1", mapOf("mode" to "invalid"), ruText))
        assertNotNull(SkillScriptSafetyPolicy.validateParameters(item, "canon", "CANONR-1", mapOf("mode" to "fast", "dryRun" to "maybe"), ruText))
        assertNotNull(SkillScriptSafetyPolicy.validateParameters(item, "canon", "CANONR-1", mapOf("mode" to "fast", "limit" to "abc"), ruText))
        assertNotNull(SkillScriptSafetyPolicy.validateParameters(item, "canon", "CANONR-1", mapOf("mode" to "fast", "note" to "x".repeat(600)), ruText))
        assertNull(
            SkillScriptSafetyPolicy.validateParameters(
                item,
                "canon",
                "CANONR-1069",
                mapOf("mode" to "fast", "dryRun" to "true", "limit" to "5", "note" to "ok"),
                ruText,
            ),
        )

        val json = SkillScriptSafetyPolicy.buildParamsJson(
            item = item,
            ticketId = "CANONR-1069",
            parameterValues = mapOf("mode" to "fast", "dryRun" to "true", "limit" to "5"),
        )
        assertEquals("{\"dryRun\":\"true\",\"limit\":\"5\",\"mode\":\"fast\",\"ticket\":\"CANONR-1069\"}", json)
    }

    @Test
    fun refusesArbitraryRawShellByDefaultAndAlwaysRefusesOneWayPublicReleases() = runTest {
        val transport = FakeRunnerTransport(online = true)
        transport.handler = { verb, _, _ ->
            when (verb) {
                RUNNER_VERB_SKILLS_LIST -> BridgeCommandOutcome.Done("r1", sampleSkillsJson, "ok")
                RUNNER_VERB_SCRIPTS_LIST -> BridgeCommandOutcome.Done("r2", sampleScriptsJson, "ok")
                else -> BridgeCommandOutcome.Done("r3", "{}", "ok")
            }
        }
        val repo = SkillScriptRunnerRepository(transport, text = ruText)
        repo.refreshCatalog()
        transport.recordedCalls.clear()

        val pwshItem = SkillOrScriptCatalogItem("pwsh", RunnerEntryKind.SAFE_SKILL, "PowerShell")
        val undiscovered = SkillOrScriptCatalogItem("custom-unlisted", RunnerEntryKind.SAFE_SKILL, "Unlisted")
        val releaseItem = SkillOrScriptCatalogItem("public-release", RunnerEntryKind.SAFE_SKILL, "Release", isOneWayRelease = true, impactLevel = RunnerImpactLevel.FORBIDDEN_ONE_WAY_RELEASE)

        assertTrue(SkillScriptSafetyPolicy.validateRunRequest(pwshItem, repo.catalog.value, mapOf("skill" to "pwsh"), ruText) is RunnerSafetyVerdict.RefusedArbitraryShell)
        assertTrue(SkillScriptSafetyPolicy.isRawShellAttempt("safe-skill", mapOf("command" to "whoami")))
        assertTrue(SkillScriptSafetyPolicy.isRawShellAttempt("bash:run", mapOf("skill" to "bash:run")))
        assertTrue(SkillScriptSafetyPolicy.isRawShellAttempt("safe-skill", mapOf("params" to "a; rm -rf /")))
        assertTrue(SkillScriptSafetyPolicy.isRawShellAttempt("safe-skill", mapOf("params" to "$(calc)")))
        assertTrue(SkillScriptSafetyPolicy.isRawShellAttempt("safe-skill", mapOf("params" to "a | b")))
        assertTrue(SkillScriptSafetyPolicy.isRawShellAttempt("safe-skill", mapOf("params" to "a\nb")))
        assertTrue(SkillScriptSafetyPolicy.validateRunRequest(undiscovered, repo.catalog.value, mapOf("skill" to "custom-unlisted"), ruText) is RunnerSafetyVerdict.RefusedUndiscoveredTarget)

        val rawShellAttempt = repo.executeItem(pwshItem, "canon", "", emptyMap())
        assertTrue(rawShellAttempt is RemoteSessionOpResult.InvalidInput)
        val releaseAttempt = repo.executeItem(releaseItem, "canon", "", emptyMap())
        assertTrue(releaseAttempt is RemoteSessionOpResult.InvalidInput)
        // Zero network calls made for refused requests.
        assertEquals(0, transport.recordedCalls.size)

        // Even with allowRawShellRemote = true, one-way public release tokens remain unconditionally blocked.
        val rawEnabledCatalog = SkillScriptCatalogSnapshot(
            skills = listOf(releaseItem),
            allowRawShellRemote = true,
        )
        for (forbidden in listOf("release", "publish", "tag", "push", "winget", "msstore", "google-play", "deploy", "setup")) {
            val verdict = SkillScriptSafetyPolicy.validateRunRequest(
                item = SkillOrScriptCatalogItem("skill-$forbidden", RunnerEntryKind.SAFE_SKILL, forbidden),
                catalog = rawEnabledCatalog,
                wireArgs = mapOf("skill" to "skill-$forbidden"),
                text = ruText,
            )
            assertTrue("Expected refusal for '$forbidden'", verdict is RunnerSafetyVerdict.RefusedOneWayRelease)
        }
    }

    @Test
    fun enforcesHighRiskGrantChecksAndOfflineReadOnlyModeWithoutSelfWidening() = runTest {
        val transport = FakeRunnerTransport(online = true)
        transport.handler = { verb, _, _ ->
            when (verb) {
                RUNNER_VERB_SKILLS_LIST -> BridgeCommandOutcome.Done("r1", sampleSkillsJson, "ok")
                RUNNER_VERB_SCRIPTS_LIST -> BridgeCommandOutcome.Done("r2", sampleScriptsJson, "ok")
                RUNNER_VERB_SKILL_RUN -> BridgeCommandOutcome.MissingGrant(verb, "high-risk-grant-required", 403)
                else -> BridgeCommandOutcome.Done("r3", "{}", "ok")
            }
        }
        val repo = SkillScriptRunnerRepository(transport, text = ruText)
        repo.refreshCatalog()
        val safeSkill = repo.catalog.value.skills.first { it.id == "spec-to-audit" }
        transport.recordedCalls.clear()

        val denied = repo.executeItem(
            item = safeSkill,
            projectKey = "canon",
            ticketId = "CANONR-1069",
            parameterValues = mapOf("mode" to "fast"),
        )
        assertTrue(denied is RemoteSessionOpResult.HighRiskGrantRequired)
        val refusal = (denied as RemoteSessionOpResult.HighRiskGrantRequired).refusal
        assertFalse(refusal.canSelfWiden)
        assertEquals(HighRiskGrantStatus.MISSING_GRANT, repo.highRiskGrantStatus.value)
        assertEquals(1, transport.recordedCalls.size)

        val gate = RunnerAccessGateResolver.resolve(
            connectionState = transport.connectionState.value,
            highRiskGrantStatus = repo.highRiskGrantStatus.value,
            lastHighRiskRefusal = repo.lastHighRiskRefusal.value,
            text = ruText,
        )
        assertTrue(gate is RunnerAccessGate.MissingHighRiskGrant)
        assertFalse((gate as RunnerAccessGate.MissingHighRiskGrant).refusal.canSelfWiden)
        assertEquals(4, gate.guidanceSteps.size)

        // AuthRejected surfaces cleanly.
        transport.handler = { verb, _, _ ->
            if (verb == RUNNER_VERB_SKILL_RUN) {
                BridgeCommandOutcome.AuthRejected(AuthRejectionKind.REVOKED_DEVICE, "device-revoked", 401)
            } else {
                BridgeCommandOutcome.Done("ok", "{}", "ok")
            }
        }
        val authErr = repo.executeItem(safeSkill, "canon", "CANONR-1069", mapOf("mode" to "fast"))
        assertTrue(authErr is RemoteSessionOpResult.AuthRejected)

        // Offline preserves cached catalog read-only and blocks execution.
        transport.online = false
        transport.connectionFlow.value = ConnectionState.Offline(2_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        val offlineRefresh = repo.refreshCatalog()
        assertTrue(offlineRefresh is RemoteSessionOpResult.Offline)
        assertEquals(2, repo.catalog.value.skills.size)
        val offlineRun = repo.executeItem(safeSkill, "canon", "CANONR-1069", mapOf("mode" to "fast"))
        assertTrue(offlineRun is RemoteSessionOpResult.Offline)
        val offlineGate = RunnerAccessGateResolver.resolve(transport.connectionState.value, repo.highRiskGrantStatus.value, null, ruText)
        assertTrue(offlineGate is RunnerAccessGate.Offline)
        assertTrue((offlineGate as RunnerAccessGate.Offline).isReadOnly)
    }

    @Test
    fun enforcesDoubleConfirmationStateMachineTimingAndTargetBinding() = runTest {
        var nowMs = 10_000L
        var idSeq = 0
        val ids = listOf("confirm-1", "confirm-2", "confirm-3")
        val transport = FakeRunnerTransport(online = true)
        transport.handler = { verb, _, _ ->
            when (verb) {
                RUNNER_VERB_SKILLS_LIST -> BridgeCommandOutcome.Done("r1", sampleSkillsJson, "ok")
                RUNNER_VERB_SCRIPTS_LIST -> BridgeCommandOutcome.Done("r2", sampleScriptsJson, "ok")
                RUNNER_VERB_SKILL_RUN -> BridgeCommandOutcome.Done("r3", """{"runId":"run-99","status":"running","message":"Started"}""", "ok")
                else -> BridgeCommandOutcome.Done("r4", "{}", "ok")
            }
        }
        val repo = SkillScriptRunnerRepository(transport, text = ruText, clockMs = { nowMs })
        val controller = SkillScriptRunnerController(
            repository = repo,
            isOnlineProvider = { transport.isOnline },
            text = ruText,
            clockMs = { nowMs },
            idFactory = { ids[idSeq++ % ids.size] },
        )
        controller.refreshCatalog()
        val highImpact = repo.catalog.value.skills.first { it.id == "cleanup-reset" }
        controller.selectItemForConfigure(highImpact, defaultProjectKey = "canon")
        transport.recordedCalls.clear()

        // Direct validation rejects missing/duplicate/timing/wrong-target proofs.
        assertEquals("double-confirmation-required", SkillScriptSafetyPolicy.validateDoubleConfirmation("cleanup-reset", null, nowMs))
        assertEquals(
            "double-confirmation-not-distinct",
            SkillScriptSafetyPolicy.validateDoubleConfirmation("cleanup-reset", DoubleConfirmationProof("a", 1_000L, "a", 3_000L, "cleanup-reset"), 4_000L),
        )
        assertEquals(
            "double-confirmation-too-close",
            SkillScriptSafetyPolicy.validateDoubleConfirmation("cleanup-reset", DoubleConfirmationProof("a", 1_000L, "b", 1_500L, "cleanup-reset"), 2_000L),
        )
        assertEquals(
            "double-confirmation-too-far-apart",
            SkillScriptSafetyPolicy.validateDoubleConfirmation("cleanup-reset", DoubleConfirmationProof("a", 1_000L, "b", 130_000L, "cleanup-reset"), 131_000L),
        )
        assertEquals(
            "double-confirmation-stale",
            SkillScriptSafetyPolicy.validateDoubleConfirmation("cleanup-reset", DoubleConfirmationProof("a", 1_000L, "b", 5_000L, "cleanup-reset"), 400_000L),
        )
        assertEquals(
            "double-confirmation-wrong-target",
            SkillScriptSafetyPolicy.validateDoubleConfirmation("cleanup-reset", DoubleConfirmationProof("a", 1_000L, "b", 3_000L, "other-skill"), 4_000L),
        )

        // First submit opens Step 1 without touching network.
        assertNull(controller.submitDraft())
        assertTrue(controller.state.value.doubleConfirmStep is RunnerDoubleConfirmStep.AwaitingFirstConfirm)
        assertEquals(0, transport.recordedCalls.size)

        controller.confirmDoubleStepOne()
        assertTrue(controller.state.value.doubleConfirmStep is RunnerDoubleConfirmStep.AwaitingSecondConfirm)

        // Too close (< 1 s) must be rejected.
        nowMs += 500L
        val tooSoon = controller.confirmDoubleStepTwo()
        assertTrue(tooSoon is RemoteSessionOpResult.InvalidInput)
        assertEquals(0, transport.recordedCalls.size)

        // After cooldown (>= 1 s), executes with confirm-first/confirm-second bound to targetId.
        nowMs += 1_500L
        val executed = controller.confirmDoubleStepTwo()
        assertTrue(executed is RemoteSessionOpResult.Success)
        assertEquals(1, transport.recordedCalls.size)
        val call = transport.recordedCalls.single()
        assertEquals(RUNNER_VERB_SKILL_RUN, call.verb)
        assertEquals("confirm-1", call.args["confirm-first"])
        assertEquals("confirm-3", call.args["confirm-second"])
        assertEquals("cleanup-reset", call.doubleConfirmation?.targetWorkerId)
    }

    @Test
    fun streamsLiveRunStatusAndBoundedAnsiStrippedOutput() = runTest {
        val transport = FakeRunnerTransport(online = true)
        transport.handler = { verb, _, _ ->
            when (verb) {
                RUNNER_VERB_SKILLS_LIST -> BridgeCommandOutcome.Done("r1", sampleSkillsJson, "ok")
                RUNNER_VERB_SCRIPTS_LIST -> BridgeCommandOutcome.Done("r2", sampleScriptsJson, "ok")
                RUNNER_VERB_SCRIPT_RUN -> BridgeCommandOutcome.Done(
                    "r3",
                    """{"runId":"run-42","sessionId":"sess-7","status":"awaiting-pc-confirm","awaitingPcConfirm":true,"message":"Approve on PC"}""",
                    "ask-on-pc",
                )
                else -> BridgeCommandOutcome.Done("r4", "{}", "ok")
            }
        }
        val repo = SkillScriptRunnerRepository(transport, text = ruText)
        repo.refreshCatalog()
        val script = repo.catalog.value.scripts.first { it.id == "fast-check" }

        val started = repo.executeItem(script, "canon", "", mapOf("profile" to "default"))
        assertTrue(started is RemoteSessionOpResult.Success)
        assertEquals(RunnerExecutionStatus.AWAITING_PC_CONFIRM, repo.activeRun.value?.status)
        assertTrue(repo.activeRun.value?.awaitingPcConfirm == true)

        val manyLines = (1..(MAX_RUN_OUTPUT_LINES + 25)).joinToString("\n") { "\u001B[32mline-$it\u001B[0m" }
        val updated = repo.applyStreamEvent(
            WireStreamEvent(
                seq = 12L,
                topic = "runner",
                eventType = "script.output",
                timestampUtc = "2026-12-25T19:00:00Z",
                entityId = "run-42",
                dataJson = """{"runId":"run-42","status":"running","output":${kotlinx.serialization.json.JsonPrimitive(manyLines).toString()}}""",
            ),
        )
        assertNotNull(updated)
        assertEquals(RunnerExecutionStatus.RUNNING, updated?.status)
        assertEquals(MAX_RUN_OUTPUT_LINES, updated?.outputLines?.size)
        assertEquals(25L, updated?.droppedLineCount)
        assertFalse(updated!!.outputLines.last().text.contains("\u001B"))
        assertEquals("line-${MAX_RUN_OUTPUT_LINES + 25}", updated.outputLines.last().text)

        val finished = repo.applyStreamEvent(
            WireStreamEvent(
                seq = 13L,
                topic = "runner",
                eventType = "script.completed",
                timestampUtc = "2026-12-25T19:00:05Z",
                entityId = "sess-7",
                dataJson = """{"sessionId":"sess-7","status":"succeeded","exitCode":0,"message":"Done"}""",
            ),
        )
        assertEquals(RunnerExecutionStatus.SUCCEEDED, finished?.status)
        assertEquals(0, finished?.exitCode)
        assertTrue(finished?.status?.isTerminal == true)
    }

    @Test
    fun ignoresAnsiOnlyAndBlankOutputChunksThenShowsScriptOutput() = runTest {
        val transport = FakeRunnerTransport(online = true)
        transport.handler = { verb, _, _ ->
            when (verb) {
                RUNNER_VERB_SKILLS_LIST -> BridgeCommandOutcome.Done("r1", sampleSkillsJson, "ok")
                RUNNER_VERB_SCRIPTS_LIST -> BridgeCommandOutcome.Done("r2", sampleScriptsJson, "ok")
                RUNNER_VERB_SCRIPT_RUN -> BridgeCommandOutcome.Done(
                    "r3",
                    """{"runId":"run-1288","sessionId":"sess-1288","status":"running","message":"Started"}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.Done("r4", "{}", "ok")
            }
        }
        val repo = SkillScriptRunnerRepository(transport, text = ruText)
        repo.refreshCatalog()
        val script = repo.catalog.value.scripts.first { it.id == "fast-check" }
        assertTrue(repo.executeItem(script, "canon", "", emptyMap()) is RemoteSessionOpResult.Success)

        val vtInit = "\u001B[?9001h\u001B[?1004h"
        val vtReset = "\u001B[?25l\u001B[2J\u001B[m\u001B[H\u001B]0;pwsh.exe\u0007\u001B[?25h"
        val afterVtOnly = repo.applyStreamEvent(
            WireStreamEvent(
                seq = 1L,
                topic = "terminal",
                eventType = "terminal.output",
                timestampUtc = "2026-12-27T02:00:00Z",
                entityId = "sess-1288",
                dataJson = """{"sessionId":"sess-1288","firstSequence":1,"lastSequence":1,"text":${kotlinx.serialization.json.JsonPrimitive(vtInit).toString()}}""",
            ),
        )
        assertNotNull(afterVtOnly)
        assertTrue("ANSI-only chunk must not add a blank output line", afterVtOnly!!.outputLines.isEmpty())

        val afterBlankAndVt = repo.applyStreamEvent(
            WireStreamEvent(
                seq = 2L,
                topic = "terminal",
                eventType = "terminal.output",
                timestampUtc = "2026-12-27T02:00:01Z",
                entityId = "sess-1288",
                dataJson = """{"sessionId":"sess-1288","firstSequence":2,"lastSequence":2,"text":${kotlinx.serialization.json.JsonPrimitive("$vtReset\r\n   \r\n").toString()}}""",
            ),
        )
        assertNotNull(afterBlankAndVt)
        assertTrue("Whitespace/ANSI-only chunk must not add blank output lines", afterBlankAndVt!!.outputLines.isEmpty())

        val afterRealText = repo.applyStreamEvent(
            WireStreamEvent(
                seq = 3L,
                topic = "terminal",
                eventType = "terminal.output",
                timestampUtc = "2026-12-27T02:00:06Z",
                entityId = "sess-1288",
                dataJson = """{"sessionId":"sess-1288","firstSequence":3,"lastSequence":3,"text":"\u001B[?25lHELLO_FROM_SCRIPT\r\n\u001B[?25h"}""",
            ),
        )
        assertNotNull(afterRealText)
        assertEquals(listOf("HELLO_FROM_SCRIPT"), afterRealText!!.outputLines.map { it.text })

        val done = repo.applyStreamEvent(
            WireStreamEvent(
                seq = 4L,
                topic = "terminal",
                eventType = "script.completed",
                timestampUtc = "2026-12-27T02:00:06Z",
                entityId = "run-1288",
                dataJson = """{"runId":"run-1288","sessionId":"sess-1288","status":"completed","exitCode":0,"message":"Done"}""",
            ),
        )
        assertEquals(RunnerExecutionStatus.SUCCEEDED, done?.status)
        assertEquals(listOf("HELLO_FROM_SCRIPT"), done?.outputLines?.map { it.text })
    }

    @Test
    fun treatsConsoleOpenedSkillRunAsNonRunningConsoleStatus() = runTest {
        val transport = FakeRunnerTransport(online = true)
        transport.handler = { verb, _, _ ->
            when (verb) {
                RUNNER_VERB_SKILLS_LIST -> BridgeCommandOutcome.Done("r1", sampleSkillsJson, "ok")
                RUNNER_VERB_SCRIPTS_LIST -> BridgeCommandOutcome.Done("r2", sampleScriptsJson, "ok")
                RUNNER_VERB_SKILL_RUN -> BridgeCommandOutcome.Done(
                    "r3",
                    """{"runId":"run-1289","sessionId":"sess-1289","skill":"spec-to-audit","status":"console-opened","agentStarted":false,"executionMode":"console-only","suggestedCommand":"/sza:spec-to-audit ALPHA-001","message":"Opened console for skill spec-to-audit (agent not started; run /sza:spec-to-audit ALPHA-001 manually)."}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.Done("r4", "{}", "ok")
            }
        }
        val repo = SkillScriptRunnerRepository(transport, text = ruText)
        repo.refreshCatalog()
        val skill = repo.catalog.value.skills.first { it.id == "spec-to-audit" }
        assertTrue(repo.executeItem(skill, "canon", "ALPHA-001", mapOf("mode" to "fast")) is RemoteSessionOpResult.Success)
        assertEquals(RunnerExecutionStatus.CONSOLE_OPENED, repo.activeRun.value?.status)
        assertFalse(repo.activeRun.value?.status?.isTerminal == true)

        val startedEvt = repo.applyStreamEvent(
            WireStreamEvent(
                seq = 1L,
                topic = "terminal",
                eventType = "skill.started",
                timestampUtc = "2026-12-27T04:00:00Z",
                entityId = "run-1289",
                dataJson = """{"runId":"run-1289","sessionId":"sess-1289","skill":"spec-to-audit","status":"console-opened","agentStarted":false,"message":"Opened console for skill spec-to-audit (agent not started; run /sza:spec-to-audit ALPHA-001 manually)."}""",
            ),
        )
        assertEquals(RunnerExecutionStatus.CONSOLE_OPENED, startedEvt?.status)

        val closedEvt = repo.applyStreamEvent(
            WireStreamEvent(
                seq = 2L,
                topic = "terminal",
                eventType = "skill.completed",
                timestampUtc = "2026-12-27T04:01:00Z",
                entityId = "run-1289",
                dataJson = """{"runId":"run-1289","sessionId":"sess-1289","status":"completed","exitCode":0,"message":"Console for skill spec-to-audit closed cleanly."}""",
            ),
        )
        assertEquals(RunnerExecutionStatus.SUCCEEDED, closedEvt?.status)
        assertEquals("Console for skill spec-to-audit closed cleanly.", closedEvt?.statusMessage)
    }
}
