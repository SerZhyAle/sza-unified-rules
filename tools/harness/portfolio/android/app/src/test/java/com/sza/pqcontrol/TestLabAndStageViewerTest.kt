package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.Base64Codec
import com.sza.pqcontrol.data.lab.TestLabRepository
import com.sza.pqcontrol.data.lab.TestLabTransport
import com.sza.pqcontrol.data.lab.TestLabWireParser
import com.sza.pqcontrol.domain.lab.AdaptiveLabLayoutResolver
import com.sza.pqcontrol.domain.lab.LabAccessGate
import com.sza.pqcontrol.domain.lab.LabAccessGateResolver
import com.sza.pqcontrol.domain.lab.LabFeedbackTone
import com.sza.pqcontrol.domain.lab.LabGrantTier
import com.sza.pqcontrol.domain.lab.LabPaneMode
import com.sza.pqcontrol.domain.lab.LabPowerState
import com.sza.pqcontrol.domain.lab.LabTargetFilter
import com.sza.pqcontrol.domain.lab.LabTargetKind
import com.sza.pqcontrol.domain.lab.LabTargetLease
import com.sza.pqcontrol.domain.lab.NO_AUTO_WAKE_ON_REFRESH
import com.sza.pqcontrol.domain.lab.PERSONAL_DEVICE_SAFETY_NOTICE
import com.sza.pqcontrol.domain.lab.StageScreenshotViewerState
import com.sza.pqcontrol.domain.lab.TestLabController
import com.sza.pqcontrol.domain.lab.TestLabOpResult
import com.sza.pqcontrol.domain.lab.TestLabProjector
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.reader.ImageZoomMath
import com.sza.pqcontrol.reader.ImageZoomState
import com.sza.pqcontrol.ui.shell.TestLabSeam
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class FakeTestLabTransport : TestLabTransport {
    private val _connectionState = MutableStateFlow<ConnectionState>(
        ConnectionState.Connected(EndpointKind.LAN, "192.168.1.50", 8443, 1_000L),
    )
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()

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

class TestLabAndStageViewerTest {
    private val ruText = XmlAppText("values-ru")

    @Test
    fun parsesRichAndCompactLabListRendersLeasesStatesHeldDurationAndResourceCounts() {
        val richJson = """
            {
              "capturedAtUtc": "2026-12-25T18:00:00Z",
              "resourceTokens": [
                {"poolName": "build", "heldCount": 1, "capacity": 2, "staleCount": 0},
                {"poolName": "emulator", "heldCount": 2, "capacity": 2, "staleCount": 1},
                {"poolName": "stage", "heldCount": 1, "capacity": 2, "staleCount": 0}
              ],
              "targets": [
                {
                  "key": "stage:STAGING2",
                  "displayName": "STAGING2",
                  "group": "WindowsStages",
                  "state": "Sleeping",
                  "resolution": "1920x1080",
                  "displayScale": "125%",
                  "freeDiskText": "64 GB free"
                },
                {
                  "key": "stage:STAGING",
                  "displayName": "STAGING",
                  "group": "WindowsStages",
                  "state": "Running",
                  "ownerHold": true,
                  "ownerHoldNote": "Manual DPI check",
                  "lease": {
                    "holder": "pq-worker-1",
                    "project": "canon",
                    "ticket": "CANONR-1070",
                    "reason": "UI walkthrough",
                    "ageMinutes": 15.5,
                    "isStale": false,
                    "isOwnerHold": true
                  }
                },
                {
                  "key": "device:RF8M123",
                  "displayName": "Pixel Watch / Phone",
                  "group": "AndroidDevices",
                  "state": "Offline",
                  "deviceModel": "Pixel 9",
                  "osVersion": "Android 15",
                  "batteryPercent": 82
                }
              ]
            }
        """.trimIndent()

        val richSnapshot = TestLabWireParser.parseLabList(richJson, ruText)
        assertNotNull(richSnapshot)
        richSnapshot!!
        assertEquals(3, richSnapshot.targets.size)
        assertEquals(3, richSnapshot.resourceUsage.size)
        assertEquals("Сборка: 1/2", richSnapshot.resourceUsage[0].badgeText)
        assertTrue(richSnapshot.resourceUsage[1].isAtCapacity)
        assertEquals(1, richSnapshot.resourceUsage[1].staleCount)

        val summary = TestLabProjector.summarize(richSnapshot.targets)
        assertEquals(3, summary.totalTargets)
        assertEquals(1, summary.awakeStages)
        assertEquals(1, summary.sleepingStages)
        assertEquals(1, summary.leasedCount)
        assertEquals(1, summary.ownerHeldCount)

        val projectedAll = TestLabProjector.project(richSnapshot.targets, LabTargetFilter.ALL, "", ruText)
        assertEquals(listOf("stage:STAGING", "stage:STAGING2", "device:RF8M123"), projectedAll.map { it.targetId })
        assertTrue(projectedAll[0].isOwnerHeld)
        assertEquals("15 мин", projectedAll[0].lease?.formatHeldDuration(0L, ruText))
        assertTrue(projectedAll[1].effectivePlainLanguageState(ruText).contains("не будит", ignoreCase = true))
        assertTrue(projectedAll[2].effectivePlainLanguageState(ruText).contains("Офлайн", ignoreCase = true))
        assertTrue(projectedAll[2].isPersonalDevice)

        val heldOnly = TestLabProjector.project(richSnapshot.targets, LabTargetFilter.LEASED_OR_HELD, "", ruText)
        assertEquals(listOf("stage:STAGING"), heldOnly.map { it.targetId })

        val searched = TestLabProjector.project(richSnapshot.targets, LabTargetFilter.ALL, "CANONR-1070", ruText)
        assertEquals(listOf("stage:STAGING"), searched.map { it.targetId })

        // Compact FakeSessionLabHooks format compatibility
        val compactJson = """
            {"targets":[{"id":"STAGING","awake":false,"ownerHold":true,"tokens":["stage:STAGING"]}]}
        """.trimIndent()
        val compactSnapshot = TestLabWireParser.parseLabList(compactJson, ruText)
        assertNotNull(compactSnapshot)
        compactSnapshot!!
        assertEquals(1, compactSnapshot.targets.size)
        assertEquals(LabTargetKind.WINDOWS_STAGE, compactSnapshot.targets[0].kind)
        assertEquals(LabPowerState.SLEEPING, compactSnapshot.targets[0].state)
        assertTrue(compactSnapshot.targets[0].isOwnerHeld)
        assertEquals("Стенд: 1", compactSnapshot.resourceUsage[0].badgeText)
    }

    @Test
    fun togglesOwnerHoldValidatesTargetsAndHandlesEverydayGrantRefusalWithoutSelfWidening() = runTest {
        val transport = FakeTestLabTransport()
        val repo = TestLabRepository(transport, ruText)
        val controller = TestLabController(repo, ruText) { transport.isOnline }

        // Seed lab snapshot
        transport.handler = { verb, args ->
            when (verb) {
                "lab list" -> BridgeCommandOutcome.Done(
                    "r1",
                    """{"targets":[{"id":"STAGING","kind":"windows_stage","state":"running","ownerHold":false}]}""",
                    "ok",
                )
                "lab hold" -> BridgeCommandOutcome.Done(
                    "r2",
                    """{"target":"${args["target"]}","ownerHold":${args["state"] == "on"}}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "Unexpected $verb")
            }
        }
        controller.refreshLab()
        val stage = controller.state.value.snapshot.targets.first()

        // Invalid targets refused locally before transport call
        val countBefore = transport.recordedCalls.size
        assertTrue(repo.setOwnerHold("*", true) is TestLabOpResult.InvalidInput)
        assertTrue(repo.setOwnerHold("all", true) is TestLabOpResult.InvalidInput)
        assertTrue(repo.setOwnerHold("../etc", true) is TestLabOpResult.InvalidInput)
        assertEquals(countBefore, transport.recordedCalls.size)

        // Toggle Owner Hold ON
        controller.toggleOwnerHold(stage, note = "Testing manually")
        val afterHoldOn = controller.state.value.snapshot.targets.first()
        assertTrue(afterHoldOn.isOwnerHeld)
        assertEquals("Testing manually", afterHoldOn.ownerHoldNote)
        assertEquals(LabFeedbackTone.SUCCESS, controller.state.value.feedback?.tone)

        // Toggle Owner Hold OFF
        controller.toggleOwnerHold(afterHoldOn)
        assertFalse(controller.state.value.snapshot.targets.first().isOwnerHeld)

        // Everyday grant refusal (403) sets canSelfWiden=false with zero silent retries
        transport.handler = { _, _ ->
            BridgeCommandOutcome.MissingGrant("lab hold", "everyday-grant-required", 403)
        }
        val callsBeforeRefusal = transport.recordedCalls.size
        controller.toggleOwnerHold(controller.state.value.snapshot.targets.first())
        assertEquals(callsBeforeRefusal + 1, transport.recordedCalls.size)
        assertEquals(HighRiskGrantStatus.MISSING_GRANT, controller.state.value.everydayGrantStatus)
        val refusal = controller.state.value.lastGrantRefusal
        assertNotNull(refusal)
        assertEquals(LabGrantTier.EVERYDAY, refusal!!.requiredTier)
        assertFalse(refusal.canSelfWiden)
        assertTrue(ruText.get(PERSONAL_DEVICE_SAFETY_NOTICE).contains("никогда не очищаются", ignoreCase = true))
        assertTrue(NO_AUTO_WAKE_ON_REFRESH)
    }

    @Test
    fun gatesStageWakeAndSleepBehindHighRiskGrantReclaimsMemoryAndNeverAutoWakesOnRefresh() = runTest {
        val transport = FakeTestLabTransport()
        val repo = TestLabRepository(transport, ruText)
        val controller = TestLabController(repo, ruText) { transport.isOnline }

        transport.handler = { verb, args ->
            when (verb) {
                "lab list" -> BridgeCommandOutcome.Done(
                    "r1",
                    """{"targets":[{"id":"STAGING","kind":"windows_stage","state":"sleeping"}]}""",
                    "ok",
                )
                "stage wake" -> BridgeCommandOutcome.MissingGrant("stage wake", "high-risk-grant-required", 403)
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "Unexpected $verb ${args["stage"]}")
            }
        }

        // Passive refresh calls ONLY lab list and NEVER calls stage wake
        controller.refreshLab()
        assertEquals(listOf("lab list"), transport.recordedCalls.map { it.first })
        val sleepingStage = controller.state.value.snapshot.targets.first()
        assertTrue(sleepingStage.state.isSleeping)

        // Wake refused with 403 -> zero retries, canSelfWiden=false, PC guidance shown
        controller.wakeStage(sleepingStage)
        assertEquals(listOf("lab list", "stage wake"), transport.recordedCalls.map { it.first })
        assertEquals(HighRiskGrantStatus.MISSING_GRANT, controller.state.value.highRiskGrantStatus)
        assertFalse(controller.state.value.lastGrantRefusal!!.canSelfWiden)
        assertEquals(LabGrantTier.HIGH_RISK, controller.state.value.lastGrantRefusal!!.requiredTier)

        // Subsequent wake attempt blocked locally while grant is known missing (zero extra retries)
        controller.wakeStage(sleepingStage)
        assertEquals(2, transport.recordedCalls.size)

        // Once PC grants High-Risk, wake and sleep succeed with explicit PC memory reclamation message
        val repoGranted = TestLabRepository(transport, ruText)
        val ctrlGranted = TestLabController(repoGranted, ruText) { transport.isOnline }
        transport.recordedCalls.clear()
        transport.handler = { verb, _ ->
            when (verb) {
                "lab list" -> BridgeCommandOutcome.Done(
                    "g1",
                    """{"targets":[{"id":"STAGING","kind":"windows_stage","state":"sleeping"}]}""",
                    "ok",
                )
                "stage wake" -> BridgeCommandOutcome.Done(
                    "g2",
                    """{"state":"running","message":"STAGING is awake."}""",
                    "ok",
                )
                "stage sleep" -> BridgeCommandOutcome.Done(
                    "g3",
                    """{"state":"sleeping","reclaimedMemoryMb":4096}""",
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "Unexpected $verb")
            }
        }
        ctrlGranted.refreshLab()
        ctrlGranted.wakeStage(ctrlGranted.state.value.snapshot.targets.first())
        val awakeStage = ctrlGranted.state.value.snapshot.targets.first()
        assertEquals(LabPowerState.RUNNING, awakeStage.state)

        ctrlGranted.sleepStage(awakeStage)
        assertEquals(LabPowerState.SLEEPING, ctrlGranted.state.value.snapshot.targets.first().state)
        val sleepMessage = ctrlGranted.state.value.feedback?.message.orEmpty()
        assertTrue(sleepMessage.contains("памят", ignoreCase = true))
        assertTrue(sleepMessage.contains("4096"))
    }

    @Test
    fun capturesOnDemandScreenshotDecodesBase64ClampsPinchZoomPanBoundsAndHandlesFailures() = runTest {
        val transport = FakeTestLabTransport()
        val repo = TestLabRepository(transport, ruText)
        val controller = TestLabController(repo, ruText) { transport.isOnline }

        val samplePngBytes = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
        val sampleBase64 = Base64Codec.encode(samplePngBytes)

        transport.handler = { verb, _ ->
            when (verb) {
                "lab list" -> BridgeCommandOutcome.Done(
                    "s1",
                    """
                        {"targets":[
                          {"id":"STAGING","kind":"windows_stage","state":"running"},
                          {"id":"STAGING2","kind":"windows_stage","state":"sleeping"}
                        ]}
                    """.trimIndent(),
                    "ok",
                )
                "screenshot capture" -> BridgeCommandOutcome.Done(
                    "s2",
                    """
                        {
                          "target":"STAGING",
                          "displayName":"STAGING",
                          "mimeType":"image/png",
                          "width":1920,
                          "height":1080,
                          "capturedAtUtc":"2026-12-25T18:30:00Z",
                          "imageBase64":"$sampleBase64"
                        }
                    """.trimIndent(),
                    "ok",
                )
                else -> BridgeCommandOutcome.BridgeError("failed", 1, "Unexpected $verb")
            }
        }
        controller.refreshLab()
        val awake = controller.state.value.snapshot.targets[0]
        val sleeping = controller.state.value.snapshot.targets[1]

        // Sleeping stage screenshot refused locally WITHOUT calling stage wake or screenshot capture
        val beforeSleepShot = transport.recordedCalls.size
        controller.captureScreenshot(sleeping)
        assertEquals(beforeSleepShot, transport.recordedCalls.size)
        val sleepErr = controller.state.value.screenshotViewer as StageScreenshotViewerState.Error
        assertTrue(sleepErr.isSleepingStage)
        assertFalse(sleepErr.canRetry)

        // Awake stage screenshot succeeds and decodes exact bytes via Base64Codec
        controller.captureScreenshot(awake)
        val ready = controller.state.value.screenshotViewer as StageScreenshotViewerState.Ready
        assertArrayEquals(samplePngBytes, ready.capture.imageBytes)
        assertEquals("image/png", ready.capture.mimeType)
        assertEquals(1920, ready.capture.width)
        assertEquals(1080, ready.capture.height)
        assertEquals("2026-12-25T18:30:00Z", ready.capture.capturedAtUtc)

        // Pinch-zoom & pan bounds clamping (reusing ImageZoomMath)
        controller.updateScreenshotTransform(10f, 5000f, -5000f, 400f, 800f)
        val clamped = (controller.state.value.screenshotViewer as StageScreenshotViewerState.Ready).zoom
        assertEquals(ImageZoomMath.MAX_ZOOM, clamped.scale, 0.001f)
        assertEquals(800f, clamped.offsetX, 0.001f) // 400 * (5 - 1) / 2
        assertEquals(-1600f, clamped.offsetY, 0.001f) // 800 * (5 - 1) / 2

        controller.updateScreenshotTransform(0.01f, 100f, 100f, 400f, 800f)
        val minZoom = (controller.state.value.screenshotViewer as StageScreenshotViewerState.Ready).zoom
        assertEquals(ImageZoomMath.MIN_ZOOM, minZoom.scale, 0.001f)
        assertEquals(0f, minZoom.offsetX, 0.001f)
        assertEquals(0f, minZoom.offsetY, 0.001f)

        controller.toggleScreenshotDoubleTap()
        assertEquals(ImageZoomMath.DOUBLE_TAP_ZOOM, (controller.state.value.screenshotViewer as StageScreenshotViewerState.Ready).zoom.scale, 0.001f)
        controller.resetScreenshotZoom()
        assertEquals(ImageZoomState(), (controller.state.value.screenshotViewer as StageScreenshotViewerState.Ready).zoom)

        // NaN / Infinity safety
        val safeNaN = ImageZoomMath.applyTransform(ImageZoomState(scale = 2f), Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY, 400f, 800f)
        assertEquals(2f, safeNaN.scale, 0.001f)
        assertEquals(0f, safeNaN.offsetX, 0.001f)
        assertEquals(0f, safeNaN.offsetY, 0.001f)

        // FLAG_SECURE & failure/retry handling
        transport.handler = { _, _ ->
            BridgeCommandOutcome.Done(
                "s3",
                """{"secureWindow":true}""",
                "ok",
            )
        }
        controller.refreshActiveScreenshot()
        val secErr = controller.state.value.screenshotViewer as StageScreenshotViewerState.Error
        assertTrue(secErr.message.contains("защищённое окно", ignoreCase = true))
        assertTrue(secErr.canRetry)

        // Raw BridgeError("refused", 16, "secure-window") maps to plain-language message with retry
        transport.handler = { _, _ ->
            BridgeCommandOutcome.BridgeError("refused", 16, "secure-window")
        }
        controller.refreshActiveScreenshot()
        val rawSecErr = controller.state.value.screenshotViewer as StageScreenshotViewerState.Error
        assertTrue(rawSecErr.message.contains("защищённое окно", ignoreCase = true))
        assertTrue(rawSecErr.canRetry)
        assertFalse(rawSecErr.isSleepingStage)

        // Raw BridgeError("refused", 16, "target-sleeping") maps to sleeping-stage error without retry
        transport.handler = { _, _ ->
            BridgeCommandOutcome.BridgeError("refused", 16, "target-sleeping")
        }
        controller.refreshActiveScreenshot()
        val rawSleepErr = controller.state.value.screenshotViewer as StageScreenshotViewerState.Error
        assertTrue(rawSleepErr.isSleepingStage)
        assertFalse(rawSleepErr.canRetry)
        assertTrue(rawSleepErr.message.contains("спит", ignoreCase = true))
    }

    @Test
    fun handlesOfflineFallbackReadOnlyPreservationAndAdaptiveLayoutWiring() = runTest {
        val transport = FakeTestLabTransport()
        val repo = TestLabRepository(transport, ruText)
        val controller = TestLabController(repo, ruText) { transport.isOnline }

        transport.handler = { _, _ ->
            BridgeCommandOutcome.Done(
                "o1",
                """{"targets":[{"id":"STAGING","kind":"windows_stage","state":"running"}]}""",
                "ok",
            )
        }
        controller.refreshLab()
        assertEquals(1, controller.state.value.snapshot.targets.size)

        // Go offline -> cached targets preserved read-only and mutations refused without calling transport
        transport.setConnection(ConnectionState.Offline(1_000L, OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, "PC offline"))
        val callsWhileOnline = transport.recordedCalls.size
        controller.refreshLab()
        controller.toggleOwnerHold(controller.state.value.snapshot.targets.first())
        controller.sleepStage(controller.state.value.snapshot.targets.first())
        assertEquals(callsWhileOnline, transport.recordedCalls.size)
        assertEquals(1, controller.state.value.snapshot.targets.size)

        val offlineGate = LabAccessGateResolver.resolve(
            connectionState = transport.connectionState.value,
            highRiskGrantStatus = HighRiskGrantStatus.UNKNOWN,
            everydayGrantStatus = HighRiskGrantStatus.UNKNOWN,
            lastGrantRefusal = null,
            appText = ruText,
        )
        assertTrue(offlineGate is LabAccessGate.Offline && offlineGate.cachedTargetsPreserved)

        val authGate = LabAccessGateResolver.resolve(
            connectionState = ConnectionState.AuthRejected(AuthRejectionKind.REVOKED_DEVICE, "Revoked", 1_000L),
            highRiskGrantStatus = HighRiskGrantStatus.UNKNOWN,
            everydayGrantStatus = HighRiskGrantStatus.UNKNOWN,
            lastGrantRefusal = null,
            appText = ruText,
        )
        assertTrue(authGate is LabAccessGate.AuthRejected)

        // Adaptive layout resolution
        assertEquals(LabPaneMode.STACKED_LIST, AdaptiveLabLayoutResolver.resolve(WindowWidthBucket.COMPACT))
        assertEquals(LabPaneMode.STACKED_LIST, AdaptiveLabLayoutResolver.resolve(WindowWidthBucket.MEDIUM))
        assertEquals(LabPaneMode.TWO_PANE, AdaptiveLabLayoutResolver.resolve(WindowWidthBucket.EXPANDED))

        // TestLabSeam contract
        var openedTarget: String? = null
        val seam = object : TestLabSeam {
            override val isAvailable: Boolean = true
            override fun openTestLab(targetId: String?) {
                openedTarget = targetId
            }
        }
        seam.openTestLab("STAGING")
        assertEquals("STAGING", openedTarget)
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
            assertEquals(raw, expectedMs, LabTargetLease.parseUtcEpochMs(raw))
        }
        assertEquals(null, LabTargetLease.parseUtcEpochMs("not-a-time"))
    }
}
