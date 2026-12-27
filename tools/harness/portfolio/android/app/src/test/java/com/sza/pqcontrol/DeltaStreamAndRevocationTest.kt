package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.AuthHandlingAction
import com.sza.pqcontrol.data.bridge.BridgeAuthClassifier
import com.sza.pqcontrol.data.bridge.BridgeByteCipher
import com.sza.pqcontrol.data.bridge.BridgeCertificatePin
import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.bridge.BridgeDeltaReducer
import com.sza.pqcontrol.data.bridge.BridgeTransport
import com.sza.pqcontrol.data.bridge.EncryptedFileBridgeProfileStore
import com.sza.pqcontrol.data.bridge.EndpointReachabilityProbe
import com.sza.pqcontrol.data.bridge.EndpointSelector
import com.sza.pqcontrol.data.bridge.InMemoryEcdsaKeyProvider
import com.sza.pqcontrol.data.bridge.NetworkEnvironmentProvider
import com.sza.pqcontrol.data.bridge.ReconnectBackoffPolicy
import com.sza.pqcontrol.data.bridge.WireCommandResult
import com.sza.pqcontrol.data.bridge.WirePairingEnrollmentRequest
import com.sza.pqcontrol.data.bridge.WireResponse
import com.sza.pqcontrol.data.bridge.WireSignedRequest
import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.data.bridge.WireStreamFrame
import com.sza.pqcontrol.data.bridge.WireStreamSubscribeRequest
import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.BridgeEndpointConfig
import com.sza.pqcontrol.domain.model.BridgeProfile
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.NetworkEnvironment
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.ProjectSummary
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.IOException

class DeltaStreamAndRevocationTest {
    private val ruText = XmlAppText("values-ru")

    @get:Rule
    val tempFolder = TemporaryFolder()

    private class PlainTestCipher : BridgeByteCipher {
        override fun encrypt(plaintext: ByteArray): ByteArray = plaintext.reversedArray()
        override fun decrypt(ciphertext: ByteArray): ByteArray = ciphertext.reversedArray()
    }

    private class StaticNetwork(env: NetworkEnvironment) : NetworkEnvironmentProvider {
        override val environment: StateFlow<NetworkEnvironment> = MutableStateFlow(env)
        override fun currentEnvironment(): NetworkEnvironment = environment.value
        override fun start() = Unit
        override fun stop() = Unit
    }

    @Test
    fun deltaReducerAppliesOrderedEventsAndIgnoresStaleCursor() {
        val t0 = 1_798_000_000_000L
        val s1 = BridgeDeltaReducer.applyStreamEvent(
            current = null,
            event = WireStreamEvent(
                seq = 10L,
                topic = "portfolio",
                eventType = "portfolio.summary",
                dataJson = "{\"paused\":false,\"globalStop\":false,\"workerCount\":2}",
            ),
            nowEpochMs = t0,
        )!!
        assertEquals(10L, s1.snapshotSeq)
        assertEquals(PortfolioRunState.ACTIVE, s1.runState)
        assertEquals(2, s1.activeWorkerCount)

        // Duplicate/older seq is dropped cleanly.
        assertNull(
            BridgeDeltaReducer.applyStreamEvent(
                current = s1,
                event = WireStreamEvent(seq = 10L, topic = "portfolio", eventType = "portfolio.stop-state", dataJson = "{\"paused\":true}"),
                nowEpochMs = t0 + 1000L,
            ),
        )

        val s2 = BridgeDeltaReducer.applyStreamEvent(
            current = s1,
            event = WireStreamEvent(
                seq = 11L,
                topic = "workers",
                eventType = "workers.delta",
                dataJson = "{\"activeCount\":1,\"paused\":true,\"globalStop\":false,\"changed\":[{\"slot\":1,\"repo\":\"canon\",\"ticketId\":\"CANONR-1025\",\"title\":\"Bridge\",\"provider\":\"gemini\",\"model\":\"pro\",\"phase\":\"code\",\"alertLevel\":\"warning\",\"alertReason\":\"slow\"}],\"removedSlots\":[]}",
            ),
            nowEpochMs = t0 + 2000L,
        )!!
        assertEquals(11L, s2.snapshotSeq)
        assertEquals(PortfolioRunState.PAUSED, s2.runState)
        assertEquals(1, s2.workers.size)
        assertTrue(s2.workers.single().isStalled)

        val s3 = BridgeDeltaReducer.applyStreamEvent(
            current = s2,
            event = WireStreamEvent(
                seq = 12L,
                topic = "queues",
                eventType = "queues.delta",
                dataJson = "{\"byRepo\":{\"canon\":4}}",
            ),
            nowEpochMs = t0 + 3000L,
        )!!
        assertEquals(4, s3.projects.single().runnableCount)
    }

    @Test
    fun backoffPolicyFollowsBoundedExponentialCurve() {
        val policy = ReconnectBackoffPolicy(baseDelayMs = 1_000L, maxDelayMs = 30_000L, factor = 2.0)
        assertEquals(1_000L, policy.nextDelayMs(0))
        assertEquals(2_000L, policy.nextDelayMs(1))
        assertEquals(4_000L, policy.nextDelayMs(2))
        assertEquals(8_000L, policy.nextDelayMs(3))
        assertEquals(16_000L, policy.nextDelayMs(4))
        assertEquals(30_000L, policy.nextDelayMs(5))
        assertEquals(30_000L, policy.nextDelayMs(12))
    }

    @Test
    fun authClassifierForbidsSilentRetriesAndWideningOn401And403() {
        val revoked = BridgeAuthClassifier.classify("not-permitted", "device-revoked", ruText, httpStatusCode = 401)
        assertEquals(AuthHandlingAction.REVOKED_OR_UNTRUSTED, revoked.action)
        assertTrue(revoked.userMessage.any { it in '\u0400'..'\u04FF' })
        assertFalse(revoked.shouldRetry)
        assertTrue(revoked.mustMarkRevoked)
        assertFalse(revoked.canWidenPermissions)

        val missingGrant = BridgeAuthClassifier.classify("not-permitted", "no-grant", ruText, httpStatusCode = 403)
        assertEquals(AuthHandlingAction.MISSING_GRANT, missingGrant.action)
        assertFalse(missingGrant.shouldRetry)
        assertFalse(missingGrant.mustMarkRevoked)
        assertFalse(missingGrant.canWidenPermissions)
    }

    @Test
    fun revokedStreamDisconnectStopsLoopAndMissingGrantReturnsNoRetry() = runTest {
        val dir = tempFolder.newFolder("revocation")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snap.json"))
        val queue = AtomicFileOfflineCaptureQueueStore(dir.resolve("queue.json"))
        val profileStore = EncryptedFileBridgeProfileStore(dir.resolve("profile.enc"), PlainTestCipher())
        val keys = InMemoryEcdsaKeyProvider()
        val keyInfo = keys.ensureKeyPair()
        profileStore.save(
            BridgeProfile(
                deviceId = "android-rev",
                deviceName = "Pixel",
                keyFingerprint = keyInfo.spkiSha256Fingerprint,
                endpoint = BridgeEndpointConfig("203.0.113.10", "", 48443),
                pinnedCertSha256 = "c".repeat(64),
                enrolledAtEpochMs = 1_798_000_000_000L,
            ),
        )

        var commandCalls = 0
        val transport = object : BridgeTransport {
            override suspend fun pair(host: String, port: Int, pin: BridgeCertificatePin, request: WirePairingEnrollmentRequest): WireResponse =
                throw IOException("unused")

            override suspend fun health(host: String, port: Int, pin: BridgeCertificatePin, auth: WireSignedRequest): WireResponse =
                throw IOException("unused")

            override suspend fun sendCommand(host: String, port: Int, pin: BridgeCertificatePin, signed: WireSignedRequest): WireResponse {
                commandCalls++
                return WireResponse(
                    endpoint = "/v1/command",
                    ok = false,
                    outcome = "not-permitted",
                    exitCode = 12,
                    reason = "no-grant",
                    commandResult = WireCommandResult(signed.envelope.requestId, "not-permitted", 12, "no-grant", null),
                )
            }

            override suspend fun openStream(
                host: String,
                port: Int,
                pin: BridgeCertificatePin,
                subscribeRequest: WireStreamSubscribeRequest,
                onFrame: suspend (WireStreamFrame) -> Unit,
            ) {
                onFrame(WireStreamFrame(type = "disconnected", reason = "device-revoked"))
            }
        }

        val manager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = keys,
            transport = transport,
            endpointSelector = EndpointSelector(ruText, EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = StaticNetwork(NetworkEnvironment.CELLULAR),
            snapshotCache = cache,
            captureQueue = queue,
            appText = ruText,
        )

        val grantOutcome = manager.sendCommand("worker kill", mapOf("worker" to "1"))
        assertTrue(grantOutcome is BridgeCommandOutcome.MissingGrant)
        assertEquals(1, commandCalls)
        assertFalse(profileStore.profile.value!!.revoked)

        val shouldContinue = manager.runSingleSyncCycle()
        assertFalse(shouldContinue)
        assertTrue(profileStore.profile.value!!.revoked)
        val state = manager.connectionState.value
        assertTrue(state is ConnectionState.AuthRejected)
        assertEquals(AuthRejectionKind.REVOKED_DEVICE, (state as ConnectionState.AuthRejected).kind)
    }

    @Test
    fun streamWireErrorFrameHandlesRevokedAndMissingGrantWithoutSelfWidening() = runTest {
        val dir = tempFolder.newFolder("wire-errors")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snap.json"))
        val queue = AtomicFileOfflineCaptureQueueStore(dir.resolve("queue.json"))
        val profileStore = EncryptedFileBridgeProfileStore(dir.resolve("profile.enc"), PlainTestCipher())
        val keys = InMemoryEcdsaKeyProvider()
        val keyInfo = keys.ensureKeyPair()
        val baseProfile = BridgeProfile(
            deviceId = "android-err",
            deviceName = "Emulator",
            keyFingerprint = keyInfo.spkiSha256Fingerprint,
            endpoint = BridgeEndpointConfig("127.0.0.1", "127.0.0.1", 47831),
            pinnedCertSha256 = "d".repeat(64),
            enrolledAtEpochMs = 1_798_000_000_000L,
        )

        var streamErrorReason = "no-grant"
        val transport = object : BridgeTransport {
            override suspend fun pair(host: String, port: Int, pin: BridgeCertificatePin, request: WirePairingEnrollmentRequest): WireResponse =
                throw IOException("unused")

            override suspend fun health(host: String, port: Int, pin: BridgeCertificatePin, auth: WireSignedRequest): WireResponse =
                throw IOException("unused")

            override suspend fun sendCommand(host: String, port: Int, pin: BridgeCertificatePin, signed: WireSignedRequest): WireResponse =
                throw IOException("unused")

            override suspend fun openStream(
                host: String,
                port: Int,
                pin: BridgeCertificatePin,
                subscribeRequest: WireStreamSubscribeRequest,
                onFrame: suspend (WireStreamFrame) -> Unit,
            ) {
                onFrame(WireStreamFrame(type = "", ok = false, outcome = "not-permitted", exitCode = 12, reason = streamErrorReason))
            }
        }

        val manager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = keys,
            transport = transport,
            endpointSelector = EndpointSelector(ruText, EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = StaticNetwork(NetworkEnvironment.WIFI),
            snapshotCache = cache,
            captureQueue = queue,
            appText = ruText,
        )

        profileStore.save(baseProfile)
        val grantContinue = manager.runSingleSyncCycle()
        assertFalse(grantContinue)
        assertFalse(profileStore.profile.value!!.revoked)
        val grantState = manager.connectionState.value
        assertTrue(grantState is ConnectionState.AuthRejected)
        assertEquals(AuthRejectionKind.MISSING_GRANT, (grantState as ConnectionState.AuthRejected).kind)

        streamErrorReason = "device-revoked"
        profileStore.save(baseProfile)
        val revokeContinue = manager.runSingleSyncCycle()
        assertFalse(revokeContinue)
        assertTrue(profileStore.profile.value!!.revoked)
        val revokeState = manager.connectionState.value
        assertTrue(revokeState is ConnectionState.AuthRejected)
        assertEquals(AuthRejectionKind.REVOKED_DEVICE, (revokeState as ConnectionState.AuthRejected).kind)
    }

    @Test
    fun streamEofMovesToOfflineAndSubscribedInitializesCursor() = runTest {
        val dir = tempFolder.newFolder("eof-cursor")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snap.json"))
        val queue = AtomicFileOfflineCaptureQueueStore(dir.resolve("queue.json"))
        val profileStore = EncryptedFileBridgeProfileStore(dir.resolve("profile.enc"), PlainTestCipher())
        val keys = InMemoryEcdsaKeyProvider()
        val keyInfo = keys.ensureKeyPair()
        profileStore.save(
            BridgeProfile(
                deviceId = "android-eof",
                deviceName = "Emulator",
                keyFingerprint = keyInfo.spkiSha256Fingerprint,
                endpoint = BridgeEndpointConfig("127.0.0.1", "127.0.0.1", 47831),
                pinnedCertSha256 = "e".repeat(64),
                enrolledAtEpochMs = 1_798_000_000_000L,
                lastStreamSeq = 0L,
            ),
        )

        val transport = object : BridgeTransport {
            override suspend fun pair(host: String, port: Int, pin: BridgeCertificatePin, request: WirePairingEnrollmentRequest): WireResponse =
                throw IOException("unused")

            override suspend fun health(host: String, port: Int, pin: BridgeCertificatePin, auth: WireSignedRequest): WireResponse =
                throw IOException("unused")

            override suspend fun sendCommand(host: String, port: Int, pin: BridgeCertificatePin, signed: WireSignedRequest): WireResponse =
                WireResponse(
                    endpoint = "/v1/command",
                    ok = true,
                    outcome = "done",
                    exitCode = 0,
                    commandResult = WireCommandResult(signed.envelope.requestId, "done", 0, "ok", "{}"),
                )

            override suspend fun openStream(
                host: String,
                port: Int,
                pin: BridgeCertificatePin,
                subscribeRequest: WireStreamSubscribeRequest,
                onFrame: suspend (WireStreamFrame) -> Unit,
            ) {
                onFrame(WireStreamFrame(type = "subscribed", latestSeq = 7L))
            }
        }

        val manager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = keys,
            transport = transport,
            endpointSelector = EndpointSelector(ruText, EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = StaticNetwork(NetworkEnvironment.WIFI),
            snapshotCache = cache,
            captureQueue = queue,
            appText = ruText,
        )

        val shouldContinue = manager.runSingleSyncCycle()
        assertTrue(shouldContinue)
        assertEquals(7L, profileStore.profile.value!!.lastStreamSeq)
        val state = manager.connectionState.value
        assertTrue(state is ConnectionState.Offline)
        assertEquals(OfflineReason.STREAM_DROPPED, (state as ConnectionState.Offline).reason)
    }

    @Test
    fun unpairPreservesUnpairedStateWhenOpenStreamThrowsIoError() = runTest {
        val dir = tempFolder.newFolder("unpair-race")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snap.json"))
        val queue = AtomicFileOfflineCaptureQueueStore(dir.resolve("queue.json"))
        val profileStore = EncryptedFileBridgeProfileStore(dir.resolve("profile.enc"), PlainTestCipher())
        val keys = InMemoryEcdsaKeyProvider()
        val keyInfo = keys.ensureKeyPair()
        profileStore.save(
            BridgeProfile(
                deviceId = "android-unpair",
                deviceName = "Emulator",
                keyFingerprint = keyInfo.spkiSha256Fingerprint,
                endpoint = BridgeEndpointConfig("127.0.0.1", "127.0.0.1", 47831),
                pinnedCertSha256 = "f".repeat(64),
                enrolledAtEpochMs = 1_798_000_000_000L,
            ),
        )

        val streamEntered = CompletableDeferred<Unit>()
        val releaseStream = CompletableDeferred<Unit>()
        val transport = object : BridgeTransport {
            override suspend fun pair(host: String, port: Int, pin: BridgeCertificatePin, request: WirePairingEnrollmentRequest): WireResponse =
                throw IOException("unused")

            override suspend fun health(host: String, port: Int, pin: BridgeCertificatePin, auth: WireSignedRequest): WireResponse =
                throw IOException("unused")

            override suspend fun sendCommand(host: String, port: Int, pin: BridgeCertificatePin, signed: WireSignedRequest): WireResponse =
                throw IOException("unused")

            override suspend fun openStream(
                host: String,
                port: Int,
                pin: BridgeCertificatePin,
                subscribeRequest: WireStreamSubscribeRequest,
                onFrame: suspend (WireStreamFrame) -> Unit,
            ) {
                streamEntered.complete(Unit)
                releaseStream.await()
                throw IOException("socket closed on unpair")
            }
        }

        val manager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = keys,
            transport = transport,
            endpointSelector = EndpointSelector(ruText, EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = StaticNetwork(NetworkEnvironment.WIFI),
            snapshotCache = cache,
            captureQueue = queue,
            appText = ruText,
        )

        val syncJob = launch { manager.runSingleSyncCycle() }
        streamEntered.await()
        manager.unpair()
        releaseStream.complete(Unit)
        syncJob.join()
        yield()
        assertEquals(ConnectionState.Unpaired, manager.connectionState.value)
        assertNull(profileStore.profile.value)
    }

    @Test
    fun dashboardSummaryMergesProjectsAndPreservesExistingMetadata() {
        val base = BridgeDeltaReducer.applyDashboardSummary(
            current = null,
            dataJson = "{\"paused\":false,\"globalStop\":false,\"activeWorkers\":0,\"projects\":[{\"key\":\"pq-sandbox\",\"name\":\"pq-sandbox\",\"runnableCount\":2,\"blockedCount\":1},{\"key\":\"pq-sandbox2\",\"name\":\"pq-sandbox2\",\"runnableCount\":1,\"blockedCount\":0}]}",
            nowEpochMs = 1_798_000_000_000L,
        )
        assertEquals(listOf("pq-sandbox", "pq-sandbox2"), base.projects.map { it.key })
        assertEquals(2, base.projects[0].runnableCount)
        assertEquals(1, base.projects[0].blockedCount)

        val enriched = base.copy(
            projects = base.projects.map { p ->
                if (p.key == "pq-sandbox") {
                    p.copy(
                        currentRelease = 12,
                        platformOverlay = "android",
                        supportsAndroidBuild = true,
                        artifactExtensions = listOf("apk"),
                    )
                } else {
                    p
                }
            },
        )
        val merged = BridgeDeltaReducer.applyDashboardSummary(
            current = enriched,
            dataJson = "{\"paused\":true,\"globalStop\":false,\"activeWorkers\":1,\"projects\":[{\"key\":\"pq-sandbox\",\"name\":\"pq-sandbox\",\"runnableCount\":5,\"blockedCount\":0}]}",
            nowEpochMs = 1_798_000_005_000L,
        )
        assertEquals(PortfolioRunState.PAUSED, merged.runState)
        assertEquals(1, merged.projects.size)
        val sandbox: ProjectSummary = merged.projects.single()
        assertEquals(5, sandbox.runnableCount)
        assertEquals(0, sandbox.blockedCount)
        assertEquals(12, sandbox.currentRelease)
        assertEquals("android", sandbox.platformOverlay)
        assertEquals(true, sandbox.supportsAndroidBuild)
        assertEquals(listOf("apk"), sandbox.artifactExtensions)
    }

    @Test
    fun backoffResetsAfterSuccessfulSubscription() = runBlocking {
        val dir = tempFolder.newFolder("backoff-reset")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snap.json"))
        val queue = AtomicFileOfflineCaptureQueueStore(dir.resolve("queue.json"))
        val profileStore = EncryptedFileBridgeProfileStore(dir.resolve("profile.enc"), PlainTestCipher())
        val keys = InMemoryEcdsaKeyProvider()
        val keyInfo = keys.ensureKeyPair()
        profileStore.save(
            BridgeProfile(
                deviceId = "android-backoff",
                deviceName = "Emulator",
                keyFingerprint = keyInfo.spkiSha256Fingerprint,
                endpoint = BridgeEndpointConfig("127.0.0.1", "127.0.0.1", 47831),
                pinnedCertSha256 = "a".repeat(64),
                enrolledAtEpochMs = 1_798_000_000_000L,
            ),
        )

        var cycle = 0
        var cycle3EndedMs = 0L
        var cycle4StartedMs = 0L
        val fourthAttemptReached = CompletableDeferred<Unit>()
        val transport = object : BridgeTransport {
            override suspend fun pair(host: String, port: Int, pin: BridgeCertificatePin, request: WirePairingEnrollmentRequest): WireResponse =
                throw IOException("unused")

            override suspend fun health(host: String, port: Int, pin: BridgeCertificatePin, auth: WireSignedRequest): WireResponse =
                throw IOException("unused")

            override suspend fun sendCommand(host: String, port: Int, pin: BridgeCertificatePin, signed: WireSignedRequest): WireResponse =
                WireResponse(
                    endpoint = "/v1/command",
                    ok = true,
                    outcome = "done",
                    exitCode = 0,
                    commandResult = WireCommandResult(signed.envelope.requestId, "done", 0, "ok", "{}"),
                )

            override suspend fun openStream(
                host: String,
                port: Int,
                pin: BridgeCertificatePin,
                subscribeRequest: WireStreamSubscribeRequest,
                onFrame: suspend (WireStreamFrame) -> Unit,
            ) {
                cycle++
                when (cycle) {
                    1 -> throw IOException("transient failure 1")
                    2 -> throw IOException("transient failure 2")
                    3 -> {
                        onFrame(WireStreamFrame(type = "subscribed", latestSeq = 1L))
                        cycle3EndedMs = System.currentTimeMillis()
                    }
                    else -> {
                        cycle4StartedMs = System.currentTimeMillis()
                        fourthAttemptReached.complete(Unit)
                        onFrame(WireStreamFrame(type = "disconnected", reason = "device-revoked"))
                    }
                }
            }
        }

        val manager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = keys,
            transport = transport,
            endpointSelector = EndpointSelector(ruText, EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = StaticNetwork(NetworkEnvironment.WIFI),
            snapshotCache = cache,
            captureQueue = queue,
            appText = ruText,
            backoffPolicy = ReconnectBackoffPolicy(baseDelayMs = 20L, maxDelayMs = 5_000L, factor = 20.0),
        )

        val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        manager.start(scope)
        try {
            kotlinx.coroutines.withTimeout(3_000L) {
                fourthAttemptReached.await()
            }
        } finally {
            manager.stop()
            scope.cancel()
        }
        assertEquals(4, cycle)
        val resetGapMs = cycle4StartedMs - cycle3EndedMs
        assertTrue("Expected reset backoff gap < 1000ms, got ${resetGapMs}ms", resetGapMs < 1_000L)
    }
}
