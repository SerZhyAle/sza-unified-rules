package com.sza.pqcontrol

import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.triage.ApprovalDecisionKind
import com.sza.pqcontrol.triage.DeviceTestDecisionKind
import com.sza.pqcontrol.triage.InlineDictationRequest
import com.sza.pqcontrol.triage.InlineDictationResult
import com.sza.pqcontrol.triage.InlineDictationTarget
import com.sza.pqcontrol.triage.OwnerActionDecisionKind
import com.sza.pqcontrol.triage.QuizTicketItem
import com.sza.pqcontrol.triage.SharedQuizQuestionGroup
import com.sza.pqcontrol.triage.SpecApprovalCard
import com.sza.pqcontrol.triage.TriageActionKind
import com.sza.pqcontrol.triage.TriageDecisionPolicy
import com.sza.pqcontrol.triage.TriageDeckNormalizer
import com.sza.pqcontrol.triage.TriageDeckSnapshot
import com.sza.pqcontrol.triage.TriagePolicyVerdict
import com.sza.pqcontrol.triage.UnavailableInlineVoiceDictationSeam
import com.sza.pqcontrol.triage.appendDictatedText
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TriageModelsAndPolicyTest {
    @Test
    fun deserializesCanons1059TriageListAndSortsByFreesCountDescending() {
        val rawJson = """
            {
              "capturedAtUtc": "2026-12-25T17:00:00.0000000+00:00",
              "project": "",
              "platform": "all",
              "truncated": false,
              "counts": {
                "approvals": 2,
                "questions": 2,
                "questionTickets": 3,
                "ownerActions": 2,
                "deferredOwnerActions": 0,
                "deviceTests": 2,
                "externalWaits": 1,
                "stalledTickets": 0,
                "totalWaiting": 10
              },
              "approvals": [
                {"repo":"alpha","id":"ALP-0001","ticketRef":"alpha:ALP-0001","title":"Low impact","freesCount":1,"priority":50,"ageDays":1.0},
                {"repo":"beta","id":"BET-0002","ticketRef":"beta:BET-0002","title":"High impact","freesCount":5,"priority":80,"ageDays":3.0}
              ],
              "questions": [
                {"shareKey":"q-low","questionText":"Low Q?","isShared":false,"freesCount":1,"maxPriority":40,"maxAgeDays":1.0,"affectedTickets":["alpha:ALP-0010"]},
                {"shareKey":"q-high","questionText":"High Q?","isShared":true,"freesCount":6,"maxPriority":70,"maxAgeDays":2.0,"affectedTickets":["alpha:ALP-0011","beta:BET-0012"]}
              ],
              "ownerActions": [
                {"repo":"alpha","id":"ALP-0020","ticketRef":"alpha:ALP-0020","title":"Small act","freesCount":0,"priority":20,"ageDays":1.0},
                {"repo":"beta","id":"BET-0021","ticketRef":"beta:BET-0021","title":"Big act","freesCount":4,"priority":90,"ageDays":4.0}
              ],
              "deviceTests": [
                {"repo":"alpha","id":"ALP-0030","ticketRef":"alpha:ALP-0030","title":"Web check","platform":"web","freesCount":2,"priority":30,"ageDays":1.0},
                {"repo":"beta","id":"BET-0031","ticketRef":"beta:BET-0031","title":"Phone check","platform":"android","freesCount":7,"priority":80,"ageDays":5.0}
              ]
            }
        """.trimIndent()

        val decoded = AtomicJsonFileSupport.json.decodeFromString(TriageDeckSnapshot.serializer(), rawJson)
        val sorted = decoded.sortedByImpact()

        assertEquals(listOf("beta:BET-0002", "alpha:ALP-0001"), sorted.approvals.map { it.ticketRef })
        assertEquals(listOf("q-high", "q-low"), sorted.questions.map { it.shareKey })
        assertEquals(listOf("beta:BET-0021", "alpha:ALP-0020"), sorted.ownerActions.map { it.ticketRef })
        assertEquals(listOf("beta:BET-0031", "alpha:ALP-0030"), sorted.deviceTests.map { it.ticketRef })
        val counts = sorted.counts.toInboxApprovalCounts()
        assertEquals(2, counts.pendingApprovals)
        assertEquals(2, counts.pendingQuestions)
        assertEquals(2, counts.pendingOwnerActions)
        assertEquals(2, counts.pendingDeviceTests)
        assertEquals(1, counts.pendingInbox)
    }

    @Test
    fun groupsRoutineQuestionsByShareKeyNeverGroupingStrategicApprovals() {
        val snapshot = TriageDeckSnapshot(
            approvals = listOf(
                SpecApprovalCard(repo = "a", id = "A-1", ticketRef = "a:A-1", title = "Approve spec", freesCount = 2),
                SpecApprovalCard(repo = "b", id = "B-1", ticketRef = "b:B-1", title = "Approve spec", freesCount = 3),
            ),
            questions = listOf(
                SharedQuizQuestionGroup(
                    shareKey = "default-timeout",
                    questionText = "Use default timeout?",
                    freesCount = 1,
                    maxPriority = 40,
                    maxAgeDays = 1.0,
                    affectedTickets = listOf("a:A-2"),
                    items = listOf(QuizTicketItem(repo = "a", id = "A-2", ticketRef = "a:A-2", freesCount = 1)),
                ),
                SharedQuizQuestionGroup(
                    shareKey = "DEFAULT-TIMEOUT",
                    questionText = "Use default timeout?",
                    freesCount = 2,
                    maxPriority = 70,
                    maxAgeDays = 4.0,
                    affectedTickets = listOf("b:B-2"),
                    items = listOf(QuizTicketItem(repo = "b", id = "B-2", ticketRef = "b:B-2", freesCount = 2)),
                ),
            ),
        )

        val normalized = TriageDeckNormalizer.normalize(snapshot)
        assertEquals(2, normalized.approvals.size)
        assertEquals(listOf("b:B-1", "a:A-1"), normalized.approvals.map { it.ticketRef })
        assertEquals(1, normalized.questions.size)
        val merged = normalized.questions.single()
        assertTrue(merged.isShared)
        assertEquals(listOf("a:A-2", "b:B-2"), merged.affectedTickets)
        assertEquals(3, merged.freesCount)
        assertEquals(70, merged.maxPriority)
        assertEquals(4.0, merged.maxAgeDays, 0.001)
    }

    @Test
    fun offlinePolicyRefusesApprovalsQuizAndOwnerActionsWhileAllowingDeviceTests() {
        val refusedOffline = listOf(
            TriageActionKind.APPROVAL_APPROVE,
            TriageActionKind.APPROVAL_REQUEST_CHANGES,
            TriageActionKind.APPROVAL_REJECT,
            TriageActionKind.QUIZ_ANSWER,
            TriageActionKind.OWNER_ACTION_DONE,
            TriageActionKind.OWNER_ACTION_DEFER,
        )
        for (action in refusedOffline) {
            assertFalse("Expected offline refusal for $action", TriageDecisionPolicy.isAllowedOffline(action))
            assertTrue(
                "Expected RefusedOffline for $action",
                TriageDecisionPolicy.evaluate(XmlAppText("values-ru"), action, isOnline = false) is TriagePolicyVerdict.RefusedOffline,
            )
            assertEquals(TriagePolicyVerdict.AllowOnline, TriageDecisionPolicy.evaluate(XmlAppText("values-ru"), action, isOnline = true))
        }

        for (action in listOf(TriageActionKind.DEVICE_TEST_PASS, TriageActionKind.DEVICE_TEST_FAIL)) {
            assertTrue(TriageDecisionPolicy.isAllowedOffline(action))
            assertEquals(TriagePolicyVerdict.AllowOfflineQueue, TriageDecisionPolicy.evaluate(XmlAppText("values-ru"), action, isOnline = false))
            assertEquals(TriagePolicyVerdict.AllowOnline, TriageDecisionPolicy.evaluate(XmlAppText("values-ru"), action, isOnline = true))
        }
    }

    @Test
    fun validatesBatchApprovalRefusalRequiredFieldsAndScreenshotMagicBytes() {
        for (batch in listOf("all", "ALL", "*", "a:1,b:2", "a:1;b:2")) {
            assertTrue(TriageDeckNormalizer.isBatchApprovalTarget(batch))
            assertTrue(
                TriageDecisionPolicy.validateApprovalRequest(XmlAppText("values-ru"),
                    approvalTarget = batch,
                    decision = ApprovalDecisionKind.APPROVE,
                    isOnline = true,
                ) is TriagePolicyVerdict.RefusedInvalidInput,
            )
        }

        assertTrue(
            TriageDecisionPolicy.validateApprovalRequest(XmlAppText("values-ru"),
                approvalTarget = "canon:CANONR-1060",
                decision = ApprovalDecisionKind.REQUEST_CHANGES,
                feedback = "  ",
                isOnline = true,
            ) is TriagePolicyVerdict.RefusedInvalidInput,
        )
        assertTrue(
            TriageDecisionPolicy.validateApprovalRequest(XmlAppText("values-ru"),
                approvalTarget = "canon:CANONR-1060",
                decision = ApprovalDecisionKind.REJECT,
                reason = "",
                isOnline = true,
            ) is TriagePolicyVerdict.RefusedInvalidInput,
        )
        assertTrue(
            TriageDecisionPolicy.validateOwnerAction(XmlAppText("values-ru"),
                target = "canon:CANONR-1060",
                decision = OwnerActionDecisionKind.DONE,
                observed = "",
                isOnline = true,
            ) is TriagePolicyVerdict.RefusedInvalidInput,
        )

        val png = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00)
        val jpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte())
        val webp = byteArrayOf(0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50)
        assertEquals(".png", TriageDecisionPolicy.detectSupportedImageExtension(png))
        assertEquals(".jpg", TriageDecisionPolicy.detectSupportedImageExtension(jpeg))
        assertEquals(".webp", TriageDecisionPolicy.detectSupportedImageExtension(webp))
        assertNull(TriageDecisionPolicy.detectSupportedImageExtension(byteArrayOf(0x01, 0x02, 0x03)))

        assertTrue(
            TriageDecisionPolicy.validateDeviceTest(XmlAppText("values-ru"),
                project = "canon",
                id = "CANONR-1060",
                decision = DeviceTestDecisionKind.FAIL,
                screenshotBytes = byteArrayOf(0x01, 0x02, 0x03),
                isOnline = false,
            ) is TriagePolicyVerdict.RefusedInvalidInput,
        )
        assertTrue(
            TriageDecisionPolicy.validateDeviceTest(XmlAppText("values-ru"),
                project = "canon",
                id = "CANONR-1060",
                decision = DeviceTestDecisionKind.FAIL,
                screenshotBytes = ByteArray(TriageDecisionPolicy.MAX_SCREENSHOT_BYTES + 1),
                isOnline = false,
            ) is TriagePolicyVerdict.RefusedInvalidInput,
        )
        assertFalse(TriageDecisionPolicy.isSafeSingleFileName("../secret.png"))
        assertFalse(TriageDecisionPolicy.isSafeSingleFileName("sub/shot.png"))
        assertTrue(TriageDecisionPolicy.isSafeSingleFileName("screen-1.png"))
    }

    @Test
    fun inlineVoiceDictationSeamFallbackAndAppendBehavior() {
        assertFalse(UnavailableInlineVoiceDictationSeam.isAvailable)
        var captured: InlineDictationResult? = null
        UnavailableInlineVoiceDictationSeam.startDictation(
            InlineDictationRequest(
                target = InlineDictationTarget.APPROVAL_REQUEST_CHANGES,
                fieldLabel = "Revision feedback",
                existingText = "Existing note.",
                projectKey = "canon",
                ticketId = "CANONR-1060",
            ),
        ) { captured = it }
        assertTrue(captured is InlineDictationResult.Unavailable)
        assertEquals("Existing note. Add retry guard.", appendDictatedText("Existing note.", "Add retry guard."))
        assertEquals("Only dictated", appendDictatedText("   ", "Only dictated"))
        assertEquals("Keep me", appendDictatedText("Keep me", "  "))
    }
}
