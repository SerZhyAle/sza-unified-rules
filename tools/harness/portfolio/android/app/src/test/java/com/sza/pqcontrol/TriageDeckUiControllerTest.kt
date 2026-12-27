package com.sza.pqcontrol

import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.reader.AtomicFileTriageAndReaderCacheStore
import com.sza.pqcontrol.triage.AtomicFileOfflineDeviceTestQueueStore
import com.sza.pqcontrol.triage.DeviceTestCard
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineDictationTarget
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.OwnerActionCard
import com.sza.pqcontrol.triage.QuizOptionCard
import com.sza.pqcontrol.triage.QuizTicketItem
import com.sza.pqcontrol.triage.SharedQuizQuestionGroup
import com.sza.pqcontrol.triage.SpecApprovalCard
import com.sza.pqcontrol.triage.TriageBridgeRepository
import com.sza.pqcontrol.triage.TriageCommandTransport
import com.sza.pqcontrol.triage.TriageDecisionResult
import com.sza.pqcontrol.triage.TriageDeckSnapshot
import com.sza.pqcontrol.triage.TriageTabKind
import com.sza.pqcontrol.ui.triage.TriageDeckController
import com.sza.pqcontrol.ui.triage.TriageDeckUiReducer
import com.sza.pqcontrol.ui.triage.TriageDeckUiState
import com.sza.pqcontrol.ui.triage.TriageSheetState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

private class FakeDeckTransport(online: Boolean = true) : TriageCommandTransport {
    private val _connectionState = MutableStateFlow<ConnectionState>(
        if (online) {
            ConnectionState.Connected(EndpointKind.LAN, "192.168.1.10", 8443, 1_000L)
        } else {
            ConnectionState.Offline(1_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        },
    )
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()
    override val isOnline: Boolean
        get() = _connectionState.value is ConnectionState.Connected

    val recordedCalls = mutableListOf<Pair<String, Map<String, String>>>()
    var handler: (String, Map<String, String>) -> BridgeCommandOutcome = { verb, _ ->
        BridgeCommandOutcome.BridgeError("failed", 1, "Unhandled: $verb")
    }

    fun setOnline(online: Boolean) {
        _connectionState.value = if (online) {
            ConnectionState.Connected(EndpointKind.LAN, "192.168.1.10", 8443, 2_000L)
        } else {
            ConnectionState.Offline(2_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        }
    }

    override suspend fun sendCommand(verb: String, args: Map<String, String>): BridgeCommandOutcome {
        recordedCalls.add(verb to args)
        if (!isOnline) {
            return BridgeCommandOutcome.Offline(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "offline")
        }
        return handler(verb, args)
    }
}

private class FakeInlineVoiceSeam(
    private val resultToEmit: InlineDictationResult,
) : InlineVoiceDictationSeam {
    override val isAvailable: Boolean = true
    val recordedRequests = mutableListOf<InlineDictationRequest>()

    override fun startDictation(
        request: InlineDictationRequest,
        onResult: (InlineDictationResult) -> Unit,
    ) {
        recordedRequests.add(request)
        onResult(resultToEmit)
    }
}

class TriageDeckUiControllerTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun createController(
        transport: FakeDeckTransport,
        voiceSeam: InlineVoiceDictationSeam = FakeInlineVoiceSeam(InlineDictationResult.Cancelled),
    ): TriageDeckController {
        val dir = tempFolder.newFolder("deck")
        val cache = AtomicFileTriageAndReaderCacheStore(File(dir, "cache.json"))
        val queue = AtomicFileOfflineDeviceTestQueueStore(XmlAppText("values-ru"), File(dir, "dt_queue.json"))
        val repo = TriageBridgeRepository(XmlAppText("values-ru"), transport, cache, queue, clockMs = { 5_000L })
        return TriageDeckController(XmlAppText("values-ru"),
            repository = repo,
            voiceDictationSeam = voiceSeam,
            initialOnline = transport.isOnline,
        )
    }

    private fun sampleDeckJson(): String = """
        {
          "capturedAtUtc": "2026-12-25T18:00:00Z",
          "approvals": [
            {
              "repo": "alpha",
              "id": "ALP-0001",
              "ticketRef": "alpha:ALP-0001",
              "title": "Alpha Export Flow",
              "whatItIs": "Adds export flow",
              "whoNeedsIt": "Desktop users",
              "whatUserWillSee": "Export button",
              "notIncluded": "Cloud sync",
              "sizeAndRisk": "Small",
              "openChoices": "Default CSV",
              "freesCount": 1,
              "priority": 40,
              "updatedAtUtc": "2026-12-25T12:00:00Z"
            },
            {
              "repo": "beta",
              "id": "BET-0002",
              "ticketRef": "beta:BET-0002",
              "title": "Beta Backup Guard",
              "whatItIs": "Protects user backups",
              "whoNeedsIt": "All users",
              "whatUserWillSee": "Safe confirmation",
              "notIncluded": "Auto delete",
              "sizeAndRisk": "Medium",
              "openChoices": "Keep 3 copies",
              "freesCount": 6,
              "priority": 80,
              "unblockChain": ["beta:BET-0010", "beta:BET-0011"],
              "updatedAtUtc": "2026-12-25T11:00:00Z"
            }
          ],
          "questions": [
            {
              "shareKey": "keep-compat",
              "questionText": "Keep legacy reader?",
              "isShared": true,
              "freesCount": 5,
              "maxPriority": 70,
              "affectedTickets": ["alpha:ALP-0020", "beta:BET-0021"],
              "items": [
                {"repo":"alpha","id":"ALP-0020","ticketRef":"alpha:ALP-0020","title":"A20"},
                {"repo":"beta","id":"BET-0021","ticketRef":"beta:BET-0021","title":"B21"}
              ],
              "options": [
                {"label":"Yes","consequence":"Backward compatible","isRecommended":true},
                {"label":"No","consequence":"Breaks old files","isRecommended":false}
              ]
            }
          ],
          "ownerActions": [
            {
              "repo": "beta",
              "id": "BET-0030",
              "ticketRef": "beta:BET-0030",
              "title": "Verify console flag",
              "primaryActionText": "Confirm toggle is off",
              "ownerClassWhy": "Owner console only",
              "freesCount": 4,
              "unblockChain": ["beta:BET-0031"]
            }
          ],
          "deviceTests": [
            {
              "repo": "alpha",
              "id": "ALP-0040",
              "ticketRef": "alpha:ALP-0040",
              "title": "Check phone layout",
              "platform": "android",
              "freesCount": 3,
              "deviceChecks": ["Rotate screen"]
            }
          ]
        }
    """.trimIndent()

    @Test
    fun approvalRequiresBottomConfirmationSheetAndDispatchesOnlyOnConfirm() = runTest {
        val transport = FakeDeckTransport(online = true)
        transport.handler = { verb, args ->
            when (verb) {
                "triage list" -> BridgeCommandOutcome.Done("r1", sampleDeckJson(), "ok")
                "approval decide" -> BridgeCommandOutcome.Done(
                    "a1",
                    """{"ticketRef":"${args["approval"]}","decision":"approve","success":true,"targetStatus":"Approved","message":"ok"}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected: $verb")
            }
        }
        val controller = createController(transport)
        controller.refresh()

        val premature = controller.confirmApprove()
        assertTrue(premature is TriageDecisionResult.RefusedInvalidInput)
        assertEquals(0, transport.recordedCalls.count { it.first == "approval decide" })

        val topCard = controller.state.value.filteredSnapshot.approvals.first()
        assertEquals("beta:BET-0002", topCard.ticketRef)
        controller.requestApprove(topCard)

        val sheet = controller.state.value.activeSheet
        assertTrue(sheet is TriageSheetState.ApproveConfirm)
        assertEquals("Beta Backup Guard", (sheet as TriageSheetState.ApproveConfirm).card.title)
        assertEquals(0, transport.recordedCalls.count { it.first == "approval decide" })

        val applied = controller.confirmApprove()
        assertTrue(applied is TriageDecisionResult.Applied)
        assertEquals(1, transport.recordedCalls.count { it.first == "approval decide" })
        val call = transport.recordedCalls.single { it.first == "approval decide" }
        assertEquals("beta:BET-0002", call.second["approval"])
        assertEquals("approve", call.second["decision"])
        assertEquals(TriageSheetState.Hidden, controller.state.value.activeSheet)
        assertEquals(1, controller.state.value.filteredSnapshot.approvals.size)
        assertEquals(1, controller.state.value.tabBadges.first { it.tab == TriageTabKind.APPROVALS }.count)
    }

    @Test
    fun zeroBatchApprovalPresenceAndIndividualCardPreservation() = runTest {
        val snapshot = TriageDeckSnapshot(
            approvals = listOf(
                SpecApprovalCard(repo = "a", id = "A-1", ticketRef = "a:A-1", title = "Spec One", freesCount = 1),
                SpecApprovalCard(repo = "b", id = "B-1", ticketRef = "b:B-1", title = "Spec One", freesCount = 4),
            ),
            deviceTests = listOf(
                DeviceTestCard(repo = "a", id = "A-9", ticketRef = "a:A-9", title = "Check", freesCount = 2),
            ),
        )
        val reduced = TriageDeckUiReducer.reduce(
            snapshot = snapshot,
            selectedTab = TriageTabKind.APPROVALS,
            selectedProject = null,
            isOnline = true,
            isLoading = false,
            isFromCache = false,
            busyTargetKey = null,
            activeSheet = TriageSheetState.Hidden,
            feedback = null,
        )
        assertEquals(2, reduced.filteredSnapshot.approvals.size)
        assertEquals(listOf("b:B-1", "a:A-1"), reduced.filteredSnapshot.approvals.map { it.ticketRef })
        assertEquals(listOf("a", "b"), reduced.availableProjects)

        val methodNames = TriageDeckController::class.java.declaredMethods.map { it.name.lowercase() }
        assertFalse(methodNames.any { it.contains("approveall") || it.contains("batchapprove") })
    }

    @Test
    fun requestChangesAndRejectRequireTextSupportInlineDictationWithoutDuplicateTicket() = runTest {
        val transport = FakeDeckTransport(online = true)
        transport.handler = { verb, args ->
            when (verb) {
                "triage list" -> BridgeCommandOutcome.Done("r1", sampleDeckJson(), "ok")
                "approval decide" -> BridgeCommandOutcome.Done(
                    "a1",
                    """{"ticketRef":"${args["approval"]}","decision":"${args["decision"]}","success":true,"targetStatus":"Draft","message":"ok"}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected: $verb")
            }
        }
        val voiceSeam = FakeInlineVoiceSeam(InlineDictationResult.Transcript("Add retry guard."))
        val controller = createController(transport, voiceSeam)
        controller.refresh()

        val card = controller.state.value.filteredSnapshot.approvals.first()
        controller.openRequestChangesSheet(card)
        val emptyChange = controller.submitRequestChanges()
        assertTrue(emptyChange is TriageDecisionResult.RefusedInvalidInput)
        assertNotNull((controller.state.value.activeSheet as TriageSheetState.RequestChanges).validationError)

        controller.startInlineDictation()
        assertEquals(
            InlineDictationTarget.APPROVAL_REQUEST_CHANGES,
            voiceSeam.recordedRequests.last().target,
        )
        assertEquals(
            "Add retry guard.",
            (controller.state.value.activeSheet as TriageSheetState.RequestChanges).feedbackText,
        )

        val changeResult = controller.submitRequestChanges()
        assertTrue(changeResult is TriageDecisionResult.Applied)
        val changeCall = transport.recordedCalls.last { it.first == "approval decide" }
        assertEquals("request-changes", changeCall.second["decision"])
        assertEquals("Add retry guard.", changeCall.second["feedback"])
        assertFalse(transport.recordedCalls.any { it.first.contains("draft") || it.first.contains("create") })

        val nextCard = controller.state.value.filteredSnapshot.approvals.first()
        controller.openRejectSheet(nextCard)
        val emptyReject = controller.submitReject()
        assertTrue(emptyReject is TriageDecisionResult.RefusedInvalidInput)
        assertNotNull((controller.state.value.activeSheet as TriageSheetState.RejectSpec).validationError)

        controller.startInlineDictation()
        assertEquals(
            InlineDictationTarget.APPROVAL_REJECT_REASON,
            voiceSeam.recordedRequests.last().target,
        )
        val rejectResult = controller.submitReject()
        assertTrue(rejectResult is TriageDecisionResult.Applied)
        val rejectCall = transport.recordedCalls.last { it.first == "approval decide" }
        assertEquals("reject", rejectCall.second["decision"])
        assertEquals("Add retry guard.", rejectCall.second["reason"])
    }

    @Test
    fun sharedQuestionOneTapSettlesAllLinkedTicketsAndHandlesPartialResult() = runTest {
        val transport = FakeDeckTransport(online = true)
        transport.handler = { verb, _ ->
            when (verb) {
                "triage list" -> BridgeCommandOutcome.Done("r1", sampleDeckJson(), "ok")
                "quiz answer" -> BridgeCommandOutcome.Done(
                    "q1",
                    """{"shareKey":"keep-compat","affectedTickets":["alpha:ALP-0020","beta:BET-0021"],"allSucceeded":true,"message":"ok","results":[{"ticketRef":"alpha:ALP-0020","success":true,"targetStatus":"Draft","message":"ok"},{"ticketRef":"beta:BET-0021","success":true,"targetStatus":"Draft","message":"ok"}]}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected: $verb")
            }
        }
        val controller = createController(transport)
        controller.refresh()

        val group = controller.state.value.filteredSnapshot.questions.single()
        val recommended = group.options.first { it.isRecommended }
        val settled = controller.answerQuestion(group, recommended)
        assertTrue(settled is TriageDecisionResult.Applied)
        assertEquals(0, controller.state.value.filteredSnapshot.questions.size)
        assertEquals(0, controller.state.value.tabBadges.first { it.tab == TriageTabKind.QUESTIONS }.count)

        val partialSnapshot = TriageDeckSnapshot(
            questions = listOf(
                SharedQuizQuestionGroup(
                    shareKey = "partial-key",
                    questionText = "Keep default?",
                    isShared = true,
                    freesCount = 2,
                    affectedTickets = listOf("a:1", "b:2"),
                    items = listOf(
                        QuizTicketItem(repo = "a", id = "1", ticketRef = "a:1"),
                        QuizTicketItem(repo = "b", id = "2", ticketRef = "b:2"),
                    ),
                    options = listOf(QuizOptionCard(label = "Yes", isRecommended = true)),
                ),
            ),
        )
        val afterPartial = TriageDeckUiReducer.removeSettledQuestionGroup(
            snapshot = partialSnapshot,
            shareKey = "partial-key",
            settledTickets = listOf("a:1"),
            allSucceeded = false,
        )
        assertEquals(1, afterPartial.questions.size)
        assertEquals(listOf("b:2"), afterPartial.questions.single().affectedTickets)
        assertFalse(afterPartial.questions.single().isShared)
    }

    @Test
    fun ownerActionsDoneSheetDictationAndDeferUpdateUnblockState() = runTest {
        val transport = FakeDeckTransport(online = true)
        transport.handler = { verb, args ->
            when (verb) {
                "triage list" -> BridgeCommandOutcome.Done("r1", sampleDeckJson(), "ok")
                "owner-action decide" -> BridgeCommandOutcome.Done(
                    "o1",
                    """{"ticketRef":"${args["target"]}","decision":"${args["decision"]}","success":true,"targetStatus":"In Progress","message":"ok"}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected: $verb")
            }
        }
        val voiceSeam = FakeInlineVoiceSeam(InlineDictationResult.Transcript("Confirmed toggle is off."))
        val controller = createController(transport, voiceSeam)
        controller.refresh()

        val actionCard: OwnerActionCard = controller.state.value.filteredSnapshot.ownerActions.single()
        val deferred = controller.deferOwnerAction(actionCard)
        assertTrue(deferred is TriageDecisionResult.Applied)
        assertTrue(controller.state.value.filteredSnapshot.ownerActions.single().isDeferred)
        assertEquals(0, controller.state.value.tabBadges.first { it.tab == TriageTabKind.OWNER_ACTIONS }.count)
        assertEquals(1, controller.state.value.tabBadges.first { it.tab == TriageTabKind.OWNER_ACTIONS }.secondaryCount)

        controller.openOwnerActionDoneSheet(controller.state.value.filteredSnapshot.ownerActions.single())
        val missingObserved = controller.submitOwnerActionDone()
        assertTrue(missingObserved is TriageDecisionResult.RefusedInvalidInput)

        controller.startInlineDictation()
        assertEquals(
            InlineDictationTarget.OWNER_ACTION_OBSERVED,
            voiceSeam.recordedRequests.last().target,
        )
        val done = controller.submitOwnerActionDone()
        assertTrue(done is TriageDecisionResult.Applied)
        assertTrue(controller.state.value.filteredSnapshot.ownerActions.isEmpty())
        assertEquals(TriageSheetState.Hidden, controller.state.value.activeSheet)
    }

    @Test
    fun offlineRefusalStatesGuardApprovalsQuestionsAndOwnerActions() = runTest {
        val transport = FakeDeckTransport(online = true)
        transport.handler = { verb, _ ->
            when (verb) {
                "triage list" -> BridgeCommandOutcome.Done("r1", sampleDeckJson(), "ok")
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "unexpected: $verb")
            }
        }
        val controller = createController(transport)
        controller.refresh()

        transport.setOnline(false)
        controller.setOnlineState(false)
        assertEquals(TriageDeckUiState.OFFLINE_REQUIRED_LABEL_RES, controller.state.value.offlineDisabledNoticeRes)

        val callsBefore = transport.recordedCalls.size
        val approval = controller.state.value.filteredSnapshot.approvals.first()
        val question = controller.state.value.filteredSnapshot.questions.first()
        val action = controller.state.value.filteredSnapshot.ownerActions.first()

        controller.requestApprove(approval)
        assertEquals(TriageSheetState.Hidden, controller.state.value.activeSheet)
        assertTrue(controller.state.value.feedback?.message?.contains(XmlAppText("values-ru").get(TriageDeckUiState.OFFLINE_REQUIRED_LABEL_RES)) == true)

        controller.openRequestChangesSheet(approval)
        assertEquals(TriageSheetState.Hidden, controller.state.value.activeSheet)

        controller.openRejectSheet(approval)
        assertEquals(TriageSheetState.Hidden, controller.state.value.activeSheet)

        controller.openOwnerActionDoneSheet(action)
        assertEquals(TriageSheetState.Hidden, controller.state.value.activeSheet)

        assertTrue(controller.answerQuestion(question, question.options.first()) is TriageDecisionResult.RefusedOffline)
        assertTrue(controller.deferOwnerAction(action) is TriageDecisionResult.RefusedOffline)
        assertEquals(callsBefore, transport.recordedCalls.size)

        controller.selectProjectFilter("alpha")
        assertEquals(1, controller.state.value.filteredSnapshot.approvals.size)
        assertEquals("alpha", controller.state.value.selectedProject)
        controller.setOnlineState(true)
        assertNull(controller.state.value.offlineDisabledNoticeRes)
    }
}
