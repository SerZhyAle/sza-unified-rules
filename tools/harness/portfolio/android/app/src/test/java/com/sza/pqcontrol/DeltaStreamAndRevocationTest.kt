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
import com.sza.pqcontrol.domain.model.PortfolioRunState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.IOException

class DeltaStreamAndRevocationTest {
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
        val revoked = BridgeAuthClassifier.classify("not-permitted", "device-revoked", httpStatusCode = 401)
        assertEquals(AuthHandlingAction.REVOKED_OR_UNTRUSTED, revoked.action)
        assertTrue(revoked.userMessage.any { it in '\u0400'..'\u04FF' })
        assertFalse(revoked.shouldRetry)
        assertTrue(revoked.mustMarkRevoked)
        assertFalse(revoked.canWidenPermissions)

        val missingGrant = BridgeAuthClassifier.classify("not-permitted", "no-grant", httpStatusCode = 403)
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
            endpointSelector = EndpointSelector(EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = StaticNetwork(NetworkEnvironment.CELLULAR),
            snapshotCache = cache,
            captureQueue = queue,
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
}
