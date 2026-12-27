package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.BridgeByteCipher
import com.sza.pqcontrol.data.bridge.BridgeCertificatePin
import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.bridge.BridgeTransport
import com.sza.pqcontrol.data.bridge.EncryptedFileBridgeProfileStore
import com.sza.pqcontrol.data.bridge.EndpointReachabilityProbe
import com.sza.pqcontrol.data.bridge.EndpointSelection
import com.sza.pqcontrol.data.bridge.EndpointSelector
import com.sza.pqcontrol.data.bridge.InMemoryEcdsaKeyProvider
import com.sza.pqcontrol.data.bridge.NetworkEnvironmentProvider
import com.sza.pqcontrol.data.bridge.WireCommandResult
import com.sza.pqcontrol.data.bridge.WirePairingEnrollmentRequest
import com.sza.pqcontrol.data.bridge.WireResponse
import com.sza.pqcontrol.data.bridge.WireSignedRequest
import com.sza.pqcontrol.data.bridge.WireStreamFrame
import com.sza.pqcontrol.data.bridge.WireStreamSubscribeRequest
import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.domain.model.BridgeEndpointConfig
import com.sza.pqcontrol.domain.model.BridgeProfile
import com.sza.pqcontrol.domain.model.CaptureDeliveryState
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.NetworkEnvironment
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.model.PortfolioRunState
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.IOException

class EndpointSelectorAndOfflineTest {
    private val ruText = XmlAppText("values-ru")

    @get:Rule
    val tempFolder = TemporaryFolder()

    private class FakeNetworkProvider(initial: NetworkEnvironment) : NetworkEnvironmentProvider {
        private val flow = MutableStateFlow(initial)
        override val environment: StateFlow<NetworkEnvironment> = flow
        override fun currentEnvironment(): NetworkEnvironment = flow.value
        override fun start() = Unit
        override fun stop() = Unit
        fun set(env: NetworkEnvironment) {
            flow.value = env
        }
    }

    private class XorTestCipher : BridgeByteCipher {
        override fun encrypt(plaintext: ByteArray): ByteArray = plaintext.map { (it.toInt() xor 0x5A).toByte() }.toByteArray()
        override fun decrypt(ciphertext: ByteArray): ByteArray = ciphertext.map { (it.toInt() xor 0x5A).toByte() }.toByteArray()
    }

    @Test
    fun selectsLanFirstOnWifiFallsBackToWanAndHandlesCellularAndAirplane() = runTest {
        val cfg = BridgeEndpointConfig(publicHost = "203.0.113.10", lanAddress = "192.168.1.50", port = 48443)
        val probed = mutableListOf<String>()

        val lanUpSelector = EndpointSelector(ruText, EndpointReachabilityProbe { host, _, _ ->
            probed.add(host)
            host == "192.168.1.50"
        })
        val lanWin = lanUpSelector.selectEndpoint(cfg, NetworkEnvironment.WIFI)
        assertTrue(lanWin is EndpointSelection.Selected)
        assertEquals(EndpointKind.LAN, (lanWin as EndpointSelection.Selected).candidate.kind)
        assertEquals(listOf("192.168.1.50"), probed)

        probed.clear()
        val wanFallbackSelector = EndpointSelector(ruText, EndpointReachabilityProbe { host, _, _ ->
            probed.add(host)
            host == "203.0.113.10"
        })
        val wanFallback = wanFallbackSelector.selectEndpoint(cfg, NetworkEnvironment.WIFI)
        assertTrue(wanFallback is EndpointSelection.Selected)
        assertEquals(EndpointKind.WAN, (wanFallback as EndpointSelection.Selected).candidate.kind)
        assertEquals(listOf("192.168.1.50", "203.0.113.10"), probed)

        probed.clear()
        val cellular = wanFallbackSelector.selectEndpoint(cfg, NetworkEnvironment.CELLULAR)
        assertTrue(cellular is EndpointSelection.Selected)
        assertEquals(EndpointKind.WAN, (cellular as EndpointSelection.Selected).candidate.kind)
        assertEquals(listOf("203.0.113.10"), probed)

        probed.clear()
        val airplane = wanFallbackSelector.selectEndpoint(cfg, NetworkEnvironment.AIRPLANE_MODE)
        assertTrue(airplane is EndpointSelection.Offline)
        assertEquals(OfflineReason.AIRPLANE_MODE, (airplane as EndpointSelection.Offline).reason)
        assertTrue(airplane.detail.any { it in '\u0400'..'\u04FF' })
        assertTrue(probed.isEmpty())

        val offlineAll = EndpointSelector(ruText, EndpointReachabilityProbe { _, _, _ -> false })
            .selectEndpoint(cfg, NetworkEnvironment.WIFI)
        assertTrue(offlineAll is EndpointSelection.Offline)
        assertEquals(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, (offlineAll as EndpointSelection.Offline).reason)

        val lanOnlyOnCellular = EndpointSelector(ruText, EndpointReachabilityProbe { _, _, _ -> true })
            .selectEndpoint(BridgeEndpointConfig(publicHost = "", lanAddress = "192.168.1.50", port = 48443), NetworkEnvironment.CELLULAR)
        assertTrue(lanOnlyOnCellular is EndpointSelection.Offline)
    }

    @Test
    fun offlineModePreservesSnapshotAndFlushesQueuedTasksOnReconnect() = runTest {
        val dir = tempFolder.newFolder("offline_mgr")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snapshot.json"))
        val cachedAt = 1_798_000_000_000L
        cache.save(PortfolioSnapshot(lastSyncedAtEpochMs = cachedAt, runState = PortfolioRunState.ACTIVE, activeWorkerCount = 1))

        val queue = AtomicFileOfflineCaptureQueueStore(dir.resolve("queue.json"))
        queue.enqueueText("pkt-1", "Capture bug offline", "Pixel", cachedAt + 1000L, project = "canon")

        val profileStore = EncryptedFileBridgeProfileStore(dir.resolve("profile.enc"), XorTestCipher())
        val keys = InMemoryEcdsaKeyProvider()
        val keyInfo = keys.ensureKeyPair()
        profileStore.save(
            BridgeProfile(
                deviceId = "android-1",
                deviceName = "Pixel",
                keyFingerprint = keyInfo.spkiSha256Fingerprint,
                endpoint = BridgeEndpointConfig("203.0.113.10", "192.168.1.50", 48443),
                pinnedCertSha256 = "a".repeat(64),
                enrolledAtEpochMs = cachedAt,
            ),
        )

        val network = FakeNetworkProvider(NetworkEnvironment.AIRPLANE_MODE)
        val deliveredVerbs = mutableListOf<String>()
        var connectedOnSubscribed = false
        val transport = object : BridgeTransport {
            override suspend fun pair(host: String, port: Int, pin: BridgeCertificatePin, request: WirePairingEnrollmentRequest): WireResponse =
                throw IOException("not used")

            override suspend fun health(host: String, port: Int, pin: BridgeCertificatePin, auth: WireSignedRequest): WireResponse =
                throw IOException("not used")

            override suspend fun sendCommand(host: String, port: Int, pin: BridgeCertificatePin, signed: WireSignedRequest): WireResponse {
                deliveredVerbs.add(signed.envelope.verb)
                return WireResponse(
                    endpoint = "/v1/command",
                    ok = true,
                    outcome = "done",
                    exitCode = 0,
                    reason = "ok",
                    commandResult = WireCommandResult(signed.envelope.requestId, "done", 0, "ok", "{}"),
                )
            }

            override suspend fun openStream(
                host: String,
                port: Int,
                pin: BridgeCertificatePin,
                subscribeRequest: WireStreamSubscribeRequest,
                onFrame: suspend (WireStreamFrame) -> Unit,
            ) {
                onFrame(WireStreamFrame(type = "subscribed", seq = 5L, latestSeq = 5L))
                connectedOnSubscribed = true
            }
        }

        val manager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = keys,
            transport = transport,
            endpointSelector = EndpointSelector(ruText, EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = network,
            snapshotCache = cache,
            captureQueue = queue,
            appText = ruText,
            clockMs = { cachedAt + 5000L },
        )

        manager.runSingleSyncCycle()
        val offlineState = manager.connectionState.value
        assertTrue(offlineState is ConnectionState.Offline)
        assertEquals(cachedAt, (offlineState as ConnectionState.Offline).lastUpdatedAtEpochMs)
        assertEquals(OfflineReason.AIRPLANE_MODE, offlineState.reason)
        assertEquals(CaptureDeliveryState.QUEUED, queue.items.value.single().deliveryState)

        network.set(NetworkEnvironment.WIFI)
        manager.runSingleSyncCycle()
        assertTrue(connectedOnSubscribed)
        val afterEof = manager.connectionState.value
        assertTrue(afterEof is ConnectionState.Offline)
        assertEquals(OfflineReason.STREAM_DROPPED, (afterEof as ConnectionState.Offline).reason)
        assertEquals("voice task", deliveredVerbs.first())
        assertEquals(1, deliveredVerbs.count { it == "voice task" })
        assertTrue(deliveredVerbs.contains("dashboard summary"))
        assertEquals(CaptureDeliveryState.SENT, queue.items.value.single().deliveryState)
    }

    @Test
    fun flushPendingCapturesNowRespectsOnlineStateAndRefreshesSnapshot() = runTest {
        val dir = tempFolder.newFolder("flush_now")
        val cache = AtomicFilePortfolioSnapshotCache(dir.resolve("snapshot.json"))
        val cachedAt = 1_798_000_010_000L
        cache.save(PortfolioSnapshot(lastSyncedAtEpochMs = cachedAt, runState = PortfolioRunState.ACTIVE, activeWorkerCount = 0))

        val queue = AtomicFileOfflineCaptureQueueStore(dir.resolve("queue.json"))
        queue.enqueueText("pkt-now", "Immediate capture", "Pixel", cachedAt + 1000L, project = "pq-sandbox")

        val profileStore = EncryptedFileBridgeProfileStore(dir.resolve("profile.enc"), XorTestCipher())
        val keys = InMemoryEcdsaKeyProvider()
        val keyInfo = keys.ensureKeyPair()
        profileStore.save(
            BridgeProfile(
                deviceId = "android-2",
                deviceName = "Pixel",
                keyFingerprint = keyInfo.spkiSha256Fingerprint,
                endpoint = BridgeEndpointConfig("127.0.0.1", "127.0.0.1", 48443),
                pinnedCertSha256 = "a".repeat(64),
                enrolledAtEpochMs = cachedAt,
            ),
        )

        val verbs = mutableListOf<String>()
        val managerHolder = arrayOfNulls<BridgeConnectionManager>(1)
        val transport = object : BridgeTransport {
            override suspend fun pair(host: String, port: Int, pin: BridgeCertificatePin, request: WirePairingEnrollmentRequest): WireResponse =
                throw IOException("not used")

            override suspend fun health(host: String, port: Int, pin: BridgeCertificatePin, auth: WireSignedRequest): WireResponse =
                throw IOException("not used")

            override suspend fun sendCommand(host: String, port: Int, pin: BridgeCertificatePin, signed: WireSignedRequest): WireResponse {
                verbs.add(signed.envelope.verb)
                val data = if (signed.envelope.verb == "voice task") """{"ticketId":"pq-sandbox:PQSBX1-0099","project":"pq-sandbox"}""" else "{}"
                return WireResponse(
                    endpoint = "/v1/command",
                    ok = true,
                    outcome = "done",
                    exitCode = 0,
                    reason = "ok",
                    commandResult = WireCommandResult(signed.envelope.requestId, "done", 0, "ok", data),
                )
            }

            override suspend fun openStream(
                host: String,
                port: Int,
                pin: BridgeCertificatePin,
                subscribeRequest: WireStreamSubscribeRequest,
                onFrame: suspend (WireStreamFrame) -> Unit,
            ) {
                onFrame(WireStreamFrame(type = "subscribed", seq = 1L, latestSeq = 1L))
                // Queue a second item while connected, then invoke flushPendingCapturesNow() directly.
                queue.enqueueText("pkt-while-connected", "Live capture", "Pixel", cachedAt + 2000L, project = "pq-sandbox")
                val managerRef = managerHolder[0]!!
                val flushed = managerRef.flushPendingCapturesNow()
                assertEquals(1, flushed.attempted)
                assertEquals(1, flushed.succeeded)
            }
        }

        val manager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = keys,
            transport = transport,
            endpointSelector = EndpointSelector(ruText, EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = FakeNetworkProvider(NetworkEnvironment.WIFI),
            snapshotCache = cache,
            captureQueue = queue,
            appText = ruText,
            clockMs = { cachedAt + 3000L },
        )
        managerHolder[0] = manager

        // While disconnected, flushPendingCapturesNow() is a safe no-op.
        val offlineSummary = manager.flushPendingCapturesNow()
        assertEquals(0, offlineSummary.attempted)
        assertEquals(0, offlineSummary.succeeded)

        manager.runSingleSyncCycle()
        val byId = queue.items.value.associateBy { it.packetId }
        assertEquals(CaptureDeliveryState.FILED, byId["pkt-now"]?.deliveryState)
        assertEquals(CaptureDeliveryState.FILED, byId["pkt-while-connected"]?.deliveryState)
        assertEquals(listOf("pq-sandbox:PQSBX1-0099"), byId["pkt-while-connected"]?.assignedTicketIds)
        assertTrue(verbs.contains("voice task"))
        assertTrue(verbs.contains("dashboard summary"))
    }
}
