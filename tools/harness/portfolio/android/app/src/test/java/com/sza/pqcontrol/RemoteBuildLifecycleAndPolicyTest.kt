package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.domain.build.AndroidProjectEligibilityPolicy
import com.sza.pqcontrol.domain.build.ArtifactDownloadOutcome
import com.sza.pqcontrol.domain.build.BuildFailureKind
import com.sza.pqcontrol.domain.build.BuildReadyEvent
import com.sza.pqcontrol.domain.build.BuildStage
import com.sza.pqcontrol.domain.build.RemoteBuildArtifactDownloader
import com.sza.pqcontrol.domain.build.RemoteBuildCommandGateway
import com.sza.pqcontrol.domain.build.RemoteBuildController
import com.sza.pqcontrol.domain.build.RemoteBuildSafetyPolicy
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.model.ProjectSummary
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest

class RemoteBuildLifecycleAndPolicyTest {
    private val ruText = XmlAppText("values-ru")

    @Test
    fun evaluatesAndroidProjectEligibilityAndExcludesNonAndroidProjects() {
        val explicitAndroid = ProjectSummary(
            key = "sample_mob",
            name = "Sample Mobile",
            supportsAndroidBuild = true,
        )
        val apkArtifactProject = ProjectSummary(
            key = "sample_apk",
            name = "Sample APK",
            artifactExtensions = listOf(".apk"),
        )
        val wearOverlayProject = ProjectSummary(
            key = "sample_watch",
            name = "Sample Watch",
            platformOverlay = "wear-os",
        )
        val windowsProject = ProjectSummary(
            key = "sample_win",
            name = "Sample Win",
            platformOverlay = "windows-desktop",
            artifactExtensions = listOf(".exe", ".msix"),
        )
        val disabledAndroid = ProjectSummary(
            key = "sample_off",
            name = "Sample Disabled",
            platformOverlay = "android",
            supportsAndroidBuild = false,
        )
        val unknownProject = ProjectSummary(
            key = "sample_unknown",
            name = "Sample Unknown",
        )

        assertTrue(AndroidProjectEligibilityPolicy.evaluate(explicitAndroid, ruText).isEligible)
        assertTrue(AndroidProjectEligibilityPolicy.evaluate(apkArtifactProject, ruText).isEligible)
        assertTrue(AndroidProjectEligibilityPolicy.evaluate(wearOverlayProject, ruText).isEligible)
        assertFalse(AndroidProjectEligibilityPolicy.evaluate(windowsProject, ruText).isEligible)
        assertFalse(AndroidProjectEligibilityPolicy.evaluate(disabledAndroid, ruText).isEligible)
        assertFalse(AndroidProjectEligibilityPolicy.evaluate(unknownProject, ruText).isEligible)
        assertFalse(AndroidProjectEligibilityPolicy.evaluate(null, ruText).isEligible)
    }

    @Test
    fun refusesOneWayReleaseAndVTagArgumentsBeforeDispatch() = runTest {
        val cacheRoot = Files.createTempDirectory("pqbuild-safety-").toFile()
        try {
            val dispatchedVerbs = mutableListOf<String>()
            val controller = RemoteBuildController(
                gateway = RemoteBuildCommandGateway { verb, _ ->
                    dispatchedVerbs.add(verb)
                    BridgeCommandOutcome.Done("req-1", """{"stage":"queued"}""", "ok")
                },
                downloader = NoOpDownloader,
                cacheRootDir = cacheRoot,
                appText = ruText,
            )
            val androidProject = ProjectSummary(
                key = "sample_mob",
                name = "Sample Mobile",
                supportsAndroidBuild = true,
            )

            val forbiddenArgs = listOf(
                mapOf("task" to "bundleRelease"),
                mapOf("channel" to "google-play"),
                mapOf("tag" to "v1.2.3"),
                mapOf("action" to "publish"),
                mapOf("script" to "release.ps1"),
            )
            for (args in forbiddenArgs) {
                val state = controller.startBuildAndDeliver(androidProject, isOnline = true, extraArgs = args)
                assertEquals(BuildStage.FAILED, state.stage)
                assertEquals(BuildFailureKind.RELEASE_ACTION_FORBIDDEN, state.failureKind)
            }
            assertTrue("No forbidden command may reach the bridge", dispatchedVerbs.isEmpty())

            val safeArgs = RemoteBuildSafetyPolicy.buildSafeDebugDeliverArgs("sample_mob", ruText).getOrThrow()
            assertEquals("sample_mob", safeArgs["project"])
            assertEquals("debug-deliver", safeArgs["mode"])
            assertEquals("apk", safeArgs["artifact"])
        } finally {
            cacheRoot.deleteRecursively()
        }
    }

    @Test
    fun streamsBuildStagesFromQueuedToReadyAndEmitsBuildReadyHookForA7() = runTest {
        val cacheRoot = Files.createTempDirectory("pqbuild-stages-").toFile()
        try {
            val apkBytes = "PK\u0003\u0004synthetic-debug-apk-payload".toByteArray(Charsets.UTF_8)
            val expectedHash = sha256Hex(apkBytes)
            val readyEvents = mutableListOf<BuildReadyEvent>()
            val controller = RemoteBuildController(
                gateway = RemoteBuildCommandGateway { verb, args ->
                    assertEquals("build run", verb)
                    assertEquals("debug-deliver", args["mode"])
                    BridgeCommandOutcome.Done("req-b1", """{"buildId":"b-42","stage":"queued","version":"261225.18"}""", "ok")
                },
                downloader = object : RemoteBuildArtifactDownloader {
                    override suspend fun downloadArtifact(
                        projectKey: String,
                        buildId: String,
                        fileName: String,
                        expectedSizeBytes: Long,
                        destinationFile: File,
                        onProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit,
                    ): ArtifactDownloadOutcome {
                        destinationFile.parentFile?.mkdirs()
                        destinationFile.writeBytes(apkBytes)
                        onProgress(apkBytes.size.toLong(), apkBytes.size.toLong())
                        return ArtifactDownloadOutcome.Downloaded(
                            apkFile = destinationFile,
                            sidecarContent = "$expectedHash  $fileName\n",
                            bytesDownloaded = apkBytes.size.toLong(),
                        )
                    }
                },
                cacheRootDir = cacheRoot,
                appText = ruText,
                buildReadyListener = { event -> readyEvents.add(event) },
                clockMs = { 1766680000000L },
            )

            val project = ProjectSummary(
                key = "sample_mob",
                name = "Sample Mobile",
                supportsAndroidBuild = true,
            )
            val queued = controller.startBuildAndDeliver(project, isOnline = true)
            assertEquals(BuildStage.QUEUED, queued.stage)
            assertEquals("b-42", queued.buildId)

            val waitToken = controller.applyStreamEvent(
                WireStreamEvent(
                    seq = 2L,
                    topic = "alerts",
                    eventType = "build.waiting-token",
                    projectKey = "sample_mob",
                    entityId = "b-42",
                    dataJson = """{"buildId":"b-42","stage":"waiting_for_build_token","message":"Waiting for build token"}""",
                ),
            )
            assertEquals(BuildStage.WAITING_FOR_BUILD_TOKEN, waitToken?.stage)

            val building = controller.applyStreamEvent(
                WireStreamEvent(
                    seq = 3L,
                    topic = "alerts",
                    eventType = "build.building",
                    projectKey = "sample_mob",
                    entityId = "b-42",
                    dataJson = """{"buildId":"b-42","stage":"building","progressPercent":50}""",
                ),
            )
            assertEquals(BuildStage.BUILDING, building?.stage)
            assertEquals(50, building?.progressPercent)

            val delivering = controller.applyStreamEvent(
                WireStreamEvent(
                    seq = 4L,
                    topic = "alerts",
                    eventType = "build.delivering",
                    projectKey = "sample_mob",
                    entityId = "b-42",
                    dataJson = """{"buildId":"b-42","stage":"delivering"}""",
                ),
            )
            assertEquals(BuildStage.DELIVERING, delivering?.stage)

            val ready = controller.applyStreamEvent(
                WireStreamEvent(
                    seq = 5L,
                    topic = "alerts",
                    eventType = "build.ready",
                    projectKey = "sample_mob",
                    entityId = "b-42",
                    dataJson = """{"buildId":"b-42","stage":"ready","version":"261225.18","artifactFileName":"sample-debug.apk","sizeBytes":${apkBytes.size}}""",
                ),
            )
            assertNotNull(ready)
            assertEquals(BuildStage.READY, ready?.stage)
            assertTrue(ready?.canInstall == true)
            assertEquals(expectedHash, ready?.artifact?.verifiedSha256)
            assertEquals(1, readyEvents.size)
            assertEquals("sample-debug.apk", readyEvents.first().apkFileName)
            assertEquals(expectedHash, readyEvents.first().verifiedSha256)
        } finally {
            cacheRoot.deleteRecursively()
        }
    }

    @Test
    fun surfacesMissingHighRiskGrantOfflineAndFailedStatesWithoutSilentRetry() = runTest {
        val cacheRoot = Files.createTempDirectory("pqbuild-errors-").toFile()
        try {
            val project = ProjectSummary(
                key = "sample_mob",
                name = "Sample Mobile",
                supportsAndroidBuild = true,
            )

            var grantCalls = 0
            val grantController = RemoteBuildController(
                gateway = RemoteBuildCommandGateway { _, _ ->
                    grantCalls++
                    BridgeCommandOutcome.MissingGrant("build run", "no-grant")
                },
                downloader = NoOpDownloader,
                cacheRootDir = cacheRoot,
                appText = ruText,
            )
            val missingGrant = grantController.startBuildAndDeliver(project, isOnline = true)
            assertEquals(1, grantCalls)
            assertEquals(BuildStage.FAILED, missingGrant.stage)
            assertEquals(BuildFailureKind.MISSING_HIGH_RISK_GRANT, missingGrant.failureKind)
            assertTrue(missingGrant.failureReason.orEmpty().contains("High-Risk Control"))
            assertTrue(missingGrant.failureReason.orEmpty().contains("разрешения высокого риска"))
            assertFalse(missingGrant.canInstall)

            var offlineCalls = 0
            val offlineController = RemoteBuildController(
                gateway = RemoteBuildCommandGateway { _, _ ->
                    offlineCalls++
                    BridgeCommandOutcome.Offline(OfflineReason.NO_NETWORK)
                },
                downloader = NoOpDownloader,
                cacheRootDir = cacheRoot,
                appText = ruText,
            )
            val offlineState = offlineController.startBuildAndDeliver(project, isOnline = false)
            assertEquals(0, offlineCalls)
            assertEquals(BuildFailureKind.OFFLINE, offlineState.failureKind)

            val revokedController = RemoteBuildController(
                gateway = RemoteBuildCommandGateway { _, _ ->
                    BridgeCommandOutcome.AuthRejected(AuthRejectionKind.REVOKED_DEVICE, "revoked")
                },
                downloader = NoOpDownloader,
                cacheRootDir = cacheRoot,
                appText = ruText,
            )
            val revokedState = revokedController.startBuildAndDeliver(project, isOnline = true)
            assertEquals(BuildFailureKind.AUTH_REJECTED, revokedState.failureKind)
            assertNull(revokedState.artifact)
        } finally {
            cacheRoot.deleteRecursively()
        }
    }

    @Test
    fun alignsWithRemoteBridgeTopicsBuildArgTrackerFieldsAndSidecarMismatch() = runTest {
        assertTrue(
            "BridgeConnectionManager.DEFAULT_TOPICS must subscribe to builds",
            com.sza.pqcontrol.data.bridge.BridgeConnectionManager.DEFAULT_TOPICS.contains("builds"),
        )

        val cacheRoot = Files.createTempDirectory("pqbuild-wire-").toFile()
        try {
            val apkBytes = "PK\u0003\u0004real-bridge-wire-apk-payload".toByteArray(Charsets.UTF_8)
            val expectedHash = sha256Hex(apkBytes)
            val seenArtifactArgs = mutableListOf<Map<String, String>>()
            val project = ProjectSummary(
                key = "pq-sandbox",
                name = "pq-sandbox",
                supportsAndroidBuild = true,
            )

            val controller = RemoteBuildController(
                gateway = RemoteBuildCommandGateway { verb, args ->
                    when (verb) {
                        "build run" -> BridgeCommandOutcome.Done(
                            "req-wire-1",
                            """{"buildId":"b-wire-99","buildStage":"waiting-token","detail":"261227.04"}""",
                            "ok",
                        )
                        "build artifact" -> {
                            seenArtifactArgs.add(args)
                            val b64 = com.sza.pqcontrol.data.bridge.Base64Codec.encode(apkBytes)
                            BridgeCommandOutcome.Done(
                                "req-wire-2",
                                """{"project":"pq-sandbox","build":"${args["build"]}","name":"sandbox-app-debug.apk","totalBytes":${apkBytes.size},"hasMore":false,"sha256":"$expectedHash","sidecarSha256":"$expectedHash","dataBase64":"$b64"}""",
                                "ok",
                            )
                        }
                        else -> error("Unexpected verb: $verb")
                    }
                },
                downloader = com.sza.pqcontrol.domain.build.BridgeChunkedApkDownloader(
                    appText = ruText,
                    gateway = RemoteBuildCommandGateway { verb, args ->
                        if (verb != "build artifact") error("Unexpected verb: $verb")
                        seenArtifactArgs.add(args)
                        val b64 = com.sza.pqcontrol.data.bridge.Base64Codec.encode(apkBytes)
                        BridgeCommandOutcome.Done(
                            "req-wire-2",
                            """{"project":"pq-sandbox","build":"${args["build"]}","name":"sandbox-app-debug.apk","totalBytes":${apkBytes.size},"hasMore":false,"sha256":"$expectedHash","sidecarSha256":"$expectedHash","dataBase64":"$b64"}""",
                            "ok",
                        )
                    },
                ),
                cacheRootDir = cacheRoot,
                appText = ruText,
                clockMs = { 1766700000000L },
            )

            val started = controller.startBuildAndDeliver(project, isOnline = true)
            assertEquals(BuildStage.WAITING_FOR_BUILD_TOKEN, started.stage)
            assertEquals("b-wire-99", started.buildId)
            assertEquals("261227.04", started.statusMessage)

            // Backward/duplicate queued event for same buildId must be ignored.
            val ignoredBack = controller.applyStreamEvent(
                WireStreamEvent(
                    seq = 2L,
                    topic = "builds",
                    eventType = "build.queued",
                    projectKey = "pq-sandbox",
                    entityId = "b-wire-99",
                    dataJson = """{"buildId":"b-wire-99","project":"pq-sandbox","stage":"queued"}""",
                ),
            )
            assertEquals(BuildStage.WAITING_FOR_BUILD_TOKEN, ignoredBack?.stage)

            // Server RemoteBuildProgressTracker emits artifactName and detail (no artifactFileName/sizeBytes).
            val ready = controller.applyStreamEvent(
                WireStreamEvent(
                    seq = 3L,
                    topic = "builds",
                    eventType = "build.ready",
                    projectKey = "pq-sandbox",
                    entityId = "b-wire-99",
                    dataJson = """{"buildId":"b-wire-99","project":"pq-sandbox","stage":"ready","detail":"261227.04","artifactName":"sandbox-app-debug.apk"}""",
                ),
            )
            assertEquals(BuildStage.READY, ready?.stage)
            assertTrue(ready?.canInstall == true)
            assertEquals(expectedHash, ready?.artifact?.verifiedSha256)
            assertEquals(1, seenArtifactArgs.size)
            assertEquals("b-wire-99", seenArtifactArgs.first()["build"])
            assertNull(seenArtifactArgs.first()["buildId"])

            // Server sidecar-mismatch must map to SHA256_MISMATCH and block install.
            val mismatchController = RemoteBuildController(
                gateway = RemoteBuildCommandGateway { _, _ ->
                    BridgeCommandOutcome.Done("req-mm-1", """{"buildId":"b-mm-1","buildStage":"queued"}""", "ok")
                },
                downloader = com.sza.pqcontrol.domain.build.BridgeChunkedApkDownloader(
                    appText = ruText,
                    gateway = RemoteBuildCommandGateway { _, _ ->
                        BridgeCommandOutcome.BridgeError("failed", 1, "sidecar-mismatch")
                    },
                ),
                cacheRootDir = cacheRoot,
                appText = ruText,
            )
            mismatchController.startBuildAndDeliver(project, isOnline = true)
            val mmState = mismatchController.applyStreamEvent(
                WireStreamEvent(
                    seq = 4L,
                    topic = "builds",
                    eventType = "build.ready",
                    projectKey = "pq-sandbox",
                    entityId = "b-mm-1",
                    dataJson = """{"buildId":"b-mm-1","project":"pq-sandbox","stage":"ready","artifactName":"sandbox-app-debug.apk"}""",
                ),
            )
            assertEquals(BuildStage.FAILED, mmState?.stage)
            assertEquals(BuildFailureKind.SHA256_MISMATCH, mmState?.failureKind)
            assertFalse(mmState?.canInstall == true)
            assertNull(mmState?.artifact)

            // build run returning buildStage=failed must surface BUILD_FAILED with detail.
            val failStartController = RemoteBuildController(
                gateway = RemoteBuildCommandGateway { _, _ ->
                    BridgeCommandOutcome.Done("req-fs-1", """{"buildId":"b-fs-1","buildStage":"failed","detail":"compile-error"}""", "ok")
                },
                downloader = NoOpDownloader,
                cacheRootDir = cacheRoot,
                appText = ruText,
            )
            val fsState = failStartController.startBuildAndDeliver(project, isOnline = true)
            assertEquals(BuildStage.FAILED, fsState.stage)
            assertEquals(BuildFailureKind.BUILD_FAILED, fsState.failureKind)
            assertEquals("compile-error", fsState.failureReason)
        } finally {
            cacheRoot.deleteRecursively()
        }
    }

    private object NoOpDownloader : RemoteBuildArtifactDownloader {
        override suspend fun downloadArtifact(
            projectKey: String,
            buildId: String,
            fileName: String,
            expectedSizeBytes: Long,
            destinationFile: File,
            onProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit,
        ): ArtifactDownloadOutcome = ArtifactDownloadOutcome.Failed("unused")
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02x".format(it) }
    }
}
