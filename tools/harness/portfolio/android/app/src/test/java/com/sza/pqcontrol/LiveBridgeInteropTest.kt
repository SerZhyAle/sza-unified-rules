package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.BridgeByteCipher
import com.sza.pqcontrol.data.bridge.BridgeCertificatePin
import com.sza.pqcontrol.data.bridge.BridgeConnectionManager
import com.sza.pqcontrol.data.bridge.BridgeRequestSigner
import com.sza.pqcontrol.data.bridge.DirectTlsBridgeTransport
import com.sza.pqcontrol.data.bridge.EncryptedFileBridgeProfileStore
import com.sza.pqcontrol.data.bridge.EndpointReachabilityProbe
import com.sza.pqcontrol.data.bridge.EndpointSelector
import com.sza.pqcontrol.data.bridge.InMemoryEcdsaKeyProvider
import com.sza.pqcontrol.data.bridge.NetworkEnvironmentProvider
import com.sza.pqcontrol.data.bridge.PairingParseResult
import com.sza.pqcontrol.data.bridge.PairingPayloadParser
import com.sza.pqcontrol.data.bridge.PinMismatchException
import com.sza.pqcontrol.data.bridge.PinnedTlsSocketFactory
import com.sza.pqcontrol.data.bridge.WireCompression
import com.sza.pqcontrol.data.bridge.WirePairingEnrollmentRequest
import com.sza.pqcontrol.data.bridge.WireStreamFrame
import com.sza.pqcontrol.data.bridge.WireStreamSubscribeRequest
import com.sza.pqcontrol.data.cache.AtomicFilePortfolioSnapshotCache
import com.sza.pqcontrol.data.queue.AtomicFileOfflineCaptureQueueStore
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.NetworkEnvironment
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.UUID

/**
 * Env-gated real Kotlin-to-C# TLS/ECDSA/framing/stream interop test against sandbox-bridge.ps1.
 * Runs only when PQSHELL_LIVE_BRIDGE_STATE_FILE points to a live sandbox-bridge state JSON file.
 */
class LiveBridgeInteropTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private val json = Json { ignoreUnknownKeys = true }

    private class TestCipher : BridgeByteCipher {
        override fun encrypt(plaintext: ByteArray): ByteArray = plaintext.copyOf()
        override fun decrypt(ciphertext: ByteArray): ByteArray = ciphertext.copyOf()
    }

    private class StaticNetwork(env: NetworkEnvironment) : NetworkEnvironmentProvider {
        override val environment: StateFlow<NetworkEnvironment> = MutableStateFlow(env)
        override fun currentEnvironment(): NetworkEnvironment = environment.value
        override fun start() = Unit
        override fun stop() = Unit
    }

    private data class BridgeState(
        val host: String,
        val port: Int,
        val certFp: String,
        val spkiFp: String,
        val pairingUri: String,
        val controlDir: File,
        val streamCurrentSeq: Long,
        val repos: List<String>,
    )

    private fun readState(stateFile: File): BridgeState {
        val obj = json.parseToJsonElement(stateFile.readText(Charsets.UTF_8)).jsonObject
        val host = obj["bindAddress"]!!.jsonPrimitive.content
        val port = obj["boundPort"]!!.jsonPrimitive.int
        val certFp = obj["certSha256Fingerprint"]!!.jsonPrimitive.content
        val spkiFp = obj["spkiSha256Fingerprint"]!!.jsonPrimitive.content
        val pairingUri = obj["pairingUri"]!!.jsonPrimitive.content
        val controlDir = File(obj["controlDir"]!!.jsonPrimitive.content)
        val seq = obj["streamCurrentSeq"]?.jsonPrimitive?.long ?: 0L
        val repos = obj["repos"]!!.jsonArray.map { it.jsonPrimitive.content }
        return BridgeState(host, port, certFp, spkiFp, pairingUri, controlDir, seq, repos)
    }

    private fun writeControl(controlDir: File, name: String, content: String) {
        val target = File(controlDir, name)
        val tmp = File(controlDir, "$name.${UUID.randomUUID()}.tmp")
        tmp.writeText(content, Charsets.UTF_8)
        if (!tmp.renameTo(target)) {
            target.writeText(content, Charsets.UTF_8)
            tmp.delete()
        }
    }

    private suspend fun waitForNewPairingUri(stateFile: File, previousUri: String): BridgeState {
        val deadline = System.currentTimeMillis() + 10_000L
        while (System.currentTimeMillis() < deadline) {
            val state = readState(stateFile)
            if (state.pairingUri != previousUri && state.pairingUri.startsWith("pqshell-pair://v1?")) {
                return state
            }
            delay(150L)
        }
        error("Timed out waiting for rotated pairing URI in ${stateFile.absolutePath}")
    }

    private fun flipLastHexChar(hex: String): String {
        val last = hex.last().lowercaseChar()
        val replacement = if (last == '0') '1' else '0'
        return hex.dropLast(1) + replacement
    }

    @Test
    fun liveKotlinToCSharpTlsSigningFramingStreamRevokeAndStrictMode() = runBlocking {
        val statePath = System.getenv("PQSHELL_LIVE_BRIDGE_STATE_FILE")?.trim().orEmpty()
        assumeTrue("PQSHELL_LIVE_BRIDGE_STATE_FILE not set; skipping live interop test.", statePath.isNotEmpty())
        val stateFile = File(statePath)
        assertTrue("State file missing: $statePath", stateFile.isFile)

        var state = readState(stateFile)
        val appText = XmlAppText("values-ru")
        val validPin = BridgeCertificatePin(certSha256 = state.certFp, spkiSha256 = state.spkiFp)

        // 1. Valid TLS 1.2/1.3 cert + SPKI pin succeeds; tampered cert or SPKI pins fail closed.
        PinnedTlsSocketFactory.connectPinnedSocket(state.host, state.port, validPin, 4000, 5000, appText).use { ssl ->
            assertTrue("Expected TLSv1.2 or TLSv1.3, got ${ssl.session.protocol}", ssl.session.protocol in setOf("TLSv1.2", "TLSv1.3"))
        }
        try {
            PinnedTlsSocketFactory.connectPinnedSocket(
                state.host,
                state.port,
                BridgeCertificatePin(certSha256 = flipLastHexChar(state.certFp), spkiSha256 = state.spkiFp),
                4000,
                5000,
                appText,
            ).close()
            fail("Expected PinMismatchException for tampered cert pin")
        } catch (_: PinMismatchException) {
            // expected
        }
        try {
            PinnedTlsSocketFactory.connectPinnedSocket(
                state.host,
                state.port,
                BridgeCertificatePin(certSha256 = state.certFp, spkiSha256 = flipLastHexChar(state.spkiFp)),
                4000,
                5000,
                appText,
            ).close()
            fail("Expected PinMismatchException for tampered SPKI pin")
        } catch (_: PinMismatchException) {
            // expected
        }

        // 2. Personal mode pairing + /v1/health + /v1/command across NONE, GZIP, and DEFLATE framing.
        val parsedPersonal = PairingPayloadParser.parseUri(state.pairingUri, appText)
        assertTrue("Expected Valid pairing URI, got $parsedPersonal", parsedPersonal is PairingParseResult.Valid)
        val personalPayload = (parsedPersonal as PairingParseResult.Valid).payload

        val personalKeys = InMemoryEcdsaKeyProvider()
        val personalKeyInfo = personalKeys.ensureKeyPair()
        val personalDeviceId = "jvm-personal-${UUID.randomUUID().toString().take(8)}"
        val transportNone = DirectTlsBridgeTransport(appText = appText, compression = WireCompression.NONE)
        val transportGzip = DirectTlsBridgeTransport(appText = appText, compression = WireCompression.GZIP)
        val transportDeflate = DirectTlsBridgeTransport(appText = appText, compression = WireCompression.DEFLATE)

        val pairReply = transportNone.pair(
            state.host,
            state.port,
            validPin,
            WirePairingEnrollmentRequest(
                pairingCode = personalPayload.pairingCode,
                deviceId = personalDeviceId,
                deviceName = "JVM Interop Personal",
                publicKeySpkiBase64 = personalKeyInfo.spkiBase64,
            ),
        )
        assertTrue("Pair failed: $pairReply", pairReply.ok && pairReply.pairResult?.succeeded == true)

        for ((label, tx) in listOf("none" to transportNone, "gzip" to transportGzip, "deflate" to transportDeflate)) {
            val healthAuth = BridgeRequestSigner.signCommand(
                deviceId = personalDeviceId,
                verb = "status",
                args = emptyMap(),
                keyProvider = personalKeys,
            )
            val healthReply = tx.health(state.host, state.port, validPin, healthAuth)
            assertTrue("Health failed under $label: $healthReply", healthReply.ok && healthReply.health?.listening == true)
            assertEquals(state.port, healthReply.health!!.boundPort)

            val summaryReq = BridgeRequestSigner.signCommand(
                deviceId = personalDeviceId,
                verb = "dashboard summary",
                args = emptyMap(),
                keyProvider = personalKeys,
            )
            val summaryReply = tx.sendCommand(state.host, state.port, validPin, summaryReq)
            assertTrue("dashboard summary failed under $label: $summaryReply", summaryReply.ok)
            val summaryJson = json.parseToJsonElement(summaryReply.commandResult!!.data!!).jsonObject
            val projectKeys = summaryJson["projects"]!!.jsonArray.map { it.jsonObject["key"]!!.jsonPrimitive.content }
            for (expectedRepo in state.repos) {
                assertTrue("Missing repo $expectedRepo in dashboard summary projects $projectKeys", projectKeys.contains(expectedRepo))
            }
        }

        val sampleRepo = state.repos.first()
        for ((verb, args) in listOf(
            "workers list" to emptyMap(),
            "queue list" to mapOf("project" to sampleRepo),
            "triage list" to emptyMap(),
            "report show" to mapOf("name" to "nightly"),
        )) {
            val signed = BridgeRequestSigner.signCommand(personalDeviceId, verb, args, personalKeys)
            val reply = transportGzip.sendCommand(state.host, state.port, validPin, signed)
            assertTrue("Command '$verb' failed: $reply", reply.ok && !reply.commandResult?.data.isNullOrBlank())
        }

        // 3. Live /v1/stream snapshot, pushed delta, sinceSeq catch-up, and resync.required.
        var initialSeq = 0L
        var liveEventSeen = false
        val streamScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        val liveJob = streamScope.launch {
            val auth = BridgeRequestSigner.signCommand(personalDeviceId, "status", emptyMap(), personalKeys)
            val sub = WireStreamSubscribeRequest(
                auth = auth,
                topics = listOf("portfolio", "queues", "workers", "alerts"),
                sinceSeq = null,
                compression = "gzip",
            )
            transportGzip.openStream(state.host, state.port, validPin, sub) { frame ->
                if (frame.type == "subscribed") {
                    initialSeq = frame.latestSeq ?: 0L
                    writeControl(state.controlDir, "publish-event.cmd", "portfolio|portfolio.summary|{\"paused\":true,\"globalStop\":false,\"workerCount\":0}\n")
                } else if (frame.type == "event" && frame.event?.eventType == "portfolio.summary") {
                    liveEventSeen = true
                    throw CancellationException("received-live-event")
                }
            }
        }
        withTimeout(10_000L) {
            try {
                liveJob.join()
            } catch (_: CancellationException) {
            }
        }
        streamScope.cancel()
        assertTrue("Expected initial stream seq > 0, got $initialSeq", initialSeq > 0L)
        assertTrue("Expected live portfolio.summary event on /v1/stream", liveEventSeen)

        // Push a second event while offline, then reconnect with sinceSeq = initialSeq to verify catch-up.
        writeControl(state.controlDir, "publish-event.cmd", "portfolio|portfolio.summary|{\"paused\":false,\"globalStop\":false,\"workerCount\":0}\n")
        delay(450L)
        val caughtUpSeqs = mutableListOf<Long>()
        val catchUpScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        val catchUpJob = catchUpScope.launch {
            val auth = BridgeRequestSigner.signCommand(personalDeviceId, "status", emptyMap(), personalKeys)
            val sub = WireStreamSubscribeRequest(
                auth = auth,
                topics = listOf("portfolio", "queues", "workers", "alerts"),
                sinceSeq = initialSeq,
                compression = "deflate",
            )
            transportDeflate.openStream(state.host, state.port, validPin, sub) { frame ->
                if (frame.type == "event") {
                    frame.event?.seq?.let { caughtUpSeqs.add(it) }
                    if (caughtUpSeqs.size >= 2) {
                        throw CancellationException("caught-up")
                    }
                }
            }
        }
        withTimeout(10_000L) {
            try {
                catchUpJob.join()
            } catch (_: CancellationException) {
            }
        }
        catchUpScope.cancel()
        assertTrue("Expected >= 2 caught-up events after sinceSeq=$initialSeq, got $caughtUpSeqs", caughtUpSeqs.size >= 2)

        // Reconnect with client-ahead sinceSeq -> expect resync.required.
        var sawResync = false
        val resyncScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        val resyncJob = resyncScope.launch {
            val auth = BridgeRequestSigner.signCommand(personalDeviceId, "status", emptyMap(), personalKeys)
            val sub = WireStreamSubscribeRequest(
                auth = auth,
                topics = listOf("portfolio"),
                sinceSeq = caughtUpSeqs.last() + 50L,
                compression = "gzip",
            )
            transportGzip.openStream(state.host, state.port, validPin, sub) { frame ->
                if (frame.type == "resync.required") {
                    sawResync = true
                    throw CancellationException("resync-seen")
                }
            }
        }
        withTimeout(10_000L) {
            try {
                resyncJob.join()
            } catch (_: CancellationException) {
            }
        }
        resyncScope.cancel()
        assertTrue("Expected resync.required when sinceSeq is ahead of server", sawResync)

        // 4. Device revocation -> 401/device-revoked marks profile revoked and halts retries.
        val revDir = tempFolder.newFolder("revoke-mgr")
        val revStore = EncryptedFileBridgeProfileStore(revDir.resolve("profile.enc"), TestCipher())
        val revMgr = BridgeConnectionManager(
            profileStore = revStore,
            keyProvider = personalKeys,
            transport = transportGzip,
            endpointSelector = EndpointSelector(appText, EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = StaticNetwork(NetworkEnvironment.WIFI),
            snapshotCache = AtomicFilePortfolioSnapshotCache(revDir.resolve("snap.json")),
            captureQueue = AtomicFileOfflineCaptureQueueStore(revDir.resolve("queue.json")),
            appText = appText,
            deviceIdFactory = { personalDeviceId },
        )
        revStore.save(
            com.sza.pqcontrol.domain.model.BridgeProfile(
                deviceId = personalDeviceId,
                deviceName = "JVM Interop Personal",
                keyFingerprint = personalKeyInfo.spkiSha256Fingerprint,
                endpoint = personalPayload.toEndpointConfig(),
                pinnedCertSha256 = state.certFp,
                pinnedSpkiSha256 = state.spkiFp,
                enrolledAtEpochMs = System.currentTimeMillis(),
            ),
        )
        writeControl(state.controlDir, "revoke.cmd", personalDeviceId)
        delay(500L)
        val cmdAfterRevoke = revMgr.sendCommand("dashboard summary")
        assertTrue("Expected AuthRejected after revoke, got $cmdAfterRevoke", cmdAfterRevoke is BridgeCommandOutcome.AuthRejected)
        assertTrue("Profile must be marked revoked", revStore.profile.value?.revoked == true)
        val continueAfterRevoke = revMgr.runSingleSyncCycle()
        assertFalse("Sync loop must stop on revoked device", continueAfterRevoke)

        // 5. Strict mode: fresh pairing succeeds, /v1/stream returns no-grant -> AuthRejected(MISSING_GRANT),
        // zero self-widening; then explicit ReadOnlyGrant=Always allows stream connection.
        val oldUri = state.pairingUri
        writeControl(state.controlDir, "mode.cmd", "Strict")
        delay(300L)
        writeControl(state.controlDir, "new-pairing.cmd", "600")
        state = waitForNewPairingUri(stateFile, oldUri)

        val strictPayload = (PairingPayloadParser.parseUri(state.pairingUri, appText) as PairingParseResult.Valid).payload
        val strictKeys = InMemoryEcdsaKeyProvider()
        val strictDeviceId = "jvm-strict-${UUID.randomUUID().toString().take(8)}"
        val strictDir = tempFolder.newFolder("strict-mgr")
        val strictStore = EncryptedFileBridgeProfileStore(strictDir.resolve("profile.enc"), TestCipher())
        val strictMgr = BridgeConnectionManager(
            profileStore = strictStore,
            keyProvider = strictKeys,
            transport = transportGzip,
            endpointSelector = EndpointSelector(appText, EndpointReachabilityProbe { _, _, _ -> true }),
            networkProvider = StaticNetwork(NetworkEnvironment.WIFI),
            snapshotCache = AtomicFilePortfolioSnapshotCache(strictDir.resolve("snap.json")),
            captureQueue = AtomicFileOfflineCaptureQueueStore(strictDir.resolve("queue.json")),
            appText = appText,
            deviceIdFactory = { strictDeviceId },
        )
        val strictPair = strictMgr.pairWithPayload(strictPayload, "JVM Interop Strict")
        assertTrue("Strict pair failed: $strictPair", strictPair is com.sza.pqcontrol.data.bridge.PairingFlowResult.Paired)

        val strictContinue = strictMgr.runSingleSyncCycle()
        assertFalse("Sync loop must stop cleanly on missing read-only grant in Strict mode", strictContinue)
        val strictState = strictMgr.connectionState.value
        assertTrue("Expected AuthRejected(MISSING_GRANT), got $strictState", strictState is ConnectionState.AuthRejected)
        assertEquals(AuthRejectionKind.MISSING_GRANT, (strictState as ConnectionState.AuthRejected).kind)
        assertFalse("Missing grant must not mark device revoked", strictStore.profile.value!!.revoked)

        // Grant ReadOnly=Always via local control file and verify stream connects cleanly.
        writeControl(state.controlDir, "grant-readonly.cmd", "$strictDeviceId|Always")
        delay(450L)
        var strictStreamConnected = false
        val grantScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        val grantJob = grantScope.launch {
            val auth = BridgeRequestSigner.signCommand(strictDeviceId, "status", emptyMap(), strictKeys)
            val sub = WireStreamSubscribeRequest(
                auth = auth,
                topics = listOf("portfolio"),
                sinceSeq = null,
                compression = "gzip",
            )
            transportGzip.openStream(state.host, state.port, validPin, sub) { frame: WireStreamFrame ->
                if (frame.type == "subscribed") {
                    strictStreamConnected = true
                    throw CancellationException("strict-granted-ok")
                }
            }
        }
        withTimeout(10_000L) {
            try {
                grantJob.join()
            } catch (_: CancellationException) {
            }
        }
        grantScope.cancel()
        assertTrue("Expected /v1/stream to succeed after ReadOnlyGrant=Always", strictStreamConnected)
        assertNotNull(strictStore.profile.value)

        // Restore Personal mode on the bridge for clean teardown.
        writeControl(state.controlDir, "mode.cmd", "Personal")
        delay(250L)
    }
}
