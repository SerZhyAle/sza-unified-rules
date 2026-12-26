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

        val lanUpSelector = EndpointSelector(EndpointReachabilityProbe { host, _, _ ->
            probed.add(host)
            host == "192.168.1.50"
        })
        val lanWin = lanUpSelector.selectEndpoint(cfg, NetworkEnvironment.WIFI)
        assertTrue(lanWin is EndpointSelection.Selected)
        assertEquals(EndpointKind.LAN, (lanWin as EndpointSelection.Selected).candidate.kind)
        assertEquals(listOf("192.168.1.50"), probed)

        probed.clear()
        val wanFallbackSelector = EndpointSelector(EndpointReachabilityProbe { host, _, _ ->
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

        val offlineAll = EndpointSelector(EndpointReachabilityProbe { _, _, _ -> false })
            .selectEndpoint(cfg, NetworkEnvironment.WIFI)
        assertTrue(offlineAll is EndpointSelection.Offline)
        assertEquals(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, (offlineAll as EndpointSelection.Offline).reason)

        val lanOnlyOnCellular = EndpointSelector(EndpointReachabilityProbe { _, _, _ -> true })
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
            }
        }

        val manager = BridgeConnectionManager(
            profileStore = profileStore,
            keyProvider = keys,
            transport = transport,
            endpointSelector = EndpointSelector(EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = network,
            snapshotCache = cache,
            captureQueue = queue,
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
        assertTrue(manager.connectionState.value is ConnectionState.Connected)
        assertEquals(listOf("voice task"), deliveredVerbs)
        assertEquals(CaptureDeliveryState.SENT, queue.items.value.single().deliveryState)
    }
}
