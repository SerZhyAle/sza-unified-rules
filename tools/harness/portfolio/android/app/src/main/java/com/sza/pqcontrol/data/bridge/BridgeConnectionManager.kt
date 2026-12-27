package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.cache.PortfolioSnapshotCache
import com.sza.pqcontrol.data.queue.CaptureDeliveryResult
import com.sza.pqcontrol.data.queue.CaptureTransport
import com.sza.pqcontrol.data.queue.OfflineCaptureQueueStore
import com.sza.pqcontrol.data.queue.OfflineQueueFlusher
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.BridgeCommandOutcome
import com.sza.pqcontrol.domain.model.BridgeProfile
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.DoubleConfirmationProof
import com.sza.pqcontrol.domain.model.EndpointKind
import com.sza.pqcontrol.domain.model.OfflineCaptureQueueItem
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.model.PairingPayload
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.domain.voice.VoiceBridgeDeliveryMapper
import com.sza.pqcontrol.domain.voice.VoiceBridgeTicketIdParser
import com.sza.pqcontrol.domain.voice.VoiceLanguage
import com.sza.pqcontrol.domain.voice.VoiceTaskType
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException
import java.util.UUID

sealed interface PairingFlowResult {
    data class Paired(val profile: BridgeProfile, val endpointKind: EndpointKind) : PairingFlowResult
    data class Failed(val message: String) : PairingFlowResult
}

/**
 * Owns device pairing, smart LAN->WAN endpoint selection, live compressed event streaming
 * with cursor catch-up, honest offline state transitions, revoked-key termination, and
 * automatic offline capture queue flushing on reconnect.
 */
class BridgeConnectionManager(
    private val profileStore: BridgeProfileStore,
    private val keyProvider: DeviceKeyProvider,
    private val transport: BridgeTransport,
    private val endpointSelector: EndpointSelector,
    private val networkProvider: NetworkEnvironmentProvider,
    private val snapshotCache: PortfolioSnapshotCache,
    private val captureQueue: OfflineCaptureQueueStore,
    private val appText: AppText,
    private val backoffPolicy: ReconnectBackoffPolicy = ReconnectBackoffPolicy(),
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val deviceIdFactory: () -> String = { "android-${UUID.randomUUID().toString().take(12)}" },
    private val preprovisionedProfile: BridgeProfile? = null,
) : CaptureTransport {
    private val _connectionState = MutableStateFlow<ConnectionState>(ConnectionState.Unpaired)
    val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()

    val profile: StateFlow<BridgeProfile?> = profileStore.profile

    private val _streamEvents = MutableSharedFlow<WireStreamEvent>(extraBufferCapacity = 64)
    val streamEvents: SharedFlow<WireStreamEvent> = _streamEvents.asSharedFlow()

    @Volatile
    var onTriageDeckJsonReceived: (suspend (String) -> Unit)? = null

    private val queueFlusher = OfflineQueueFlusher(captureQueue, this)
    private val captureFlushMutex = Mutex()
    private val wakeSignal = Channel<Unit>(Channel.CONFLATED)

    private var activeScope: CoroutineScope? = null
    private var streamLoopJob: Job? = null
    private var networkWatchJob: Job? = null
    @Volatile
    private var currentCandidate: EndpointCandidate? = null
    @Volatile
    private var lastCycleReachedSubscribed: Boolean = false

    fun start(scope: CoroutineScope) {
        if (activeScope === scope && streamLoopJob?.isActive == true) return
        stop()
        activeScope = scope
        networkProvider.start()

        networkWatchJob = scope.launch {
            var lastEnv = networkProvider.currentEnvironment()
            networkProvider.environment.collectLatest { env ->
                if (env != lastEnv) {
                    lastEnv = env
                    wakeSignal.trySend(Unit)
                }
            }
        }

        streamLoopJob = scope.launch(Dispatchers.IO) {
            runConnectionLoop()
        }
    }

    fun stop() {
        streamLoopJob?.cancel()
        networkWatchJob?.cancel()
        streamLoopJob = null
        networkWatchJob = null
        activeScope = null
        currentCandidate = null
        networkProvider.stop()
    }

    fun triggerReconnect() {
        wakeSignal.trySend(Unit)
    }

    private fun restartConnectionLoop() {
        val scope = activeScope ?: run {
            wakeSignal.trySend(Unit)
            return
        }
        streamLoopJob?.cancel()
        streamLoopJob = scope.launch(Dispatchers.IO) {
            runConnectionLoop()
        }
    }

    suspend fun pairWithPayload(
        payload: PairingPayload,
        deviceName: String,
    ): PairingFlowResult {
        val nowSec = clockMs() / 1000L
        if (nowSec > payload.expiresAtEpochSec) {
            return PairingFlowResult.Failed(appText.get(R.string.pairing_error_qr_expired))
        }
        val endpointConfig = payload.toEndpointConfig()
        if (!endpointConfig.isValid()) {
            return PairingFlowResult.Failed(appText.get(R.string.bridge_error_invalid_endpoint))
        }

        _connectionState.value = ConnectionState.Connecting(null, cachedLastSyncedAt())
        val selection = endpointSelector.selectEndpoint(endpointConfig, networkProvider.currentEnvironment())
        val candidate = when (selection) {
            is EndpointSelection.Selected -> selection.candidate
            is EndpointSelection.Offline -> {
                _connectionState.value = ConnectionState.Offline(
                    lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                    reason = selection.reason,
                    detail = selection.detail,
                )
                return PairingFlowResult.Failed(selection.detail)
            }
        }

        val keyInfo = runCatching { keyProvider.ensureKeyPair() }.getOrElse { error ->
            return PairingFlowResult.Failed(
                appText.get(R.string.bridge_error_keystore_key_failed, error.message.orEmpty()),
            )
        }
        val deviceId = deviceIdFactory()
        val pin = BridgeCertificatePin(
            certSha256 = payload.certSha256Fingerprint,
            spkiSha256 = payload.spkiSha256Fingerprint,
        )
        val request = WirePairingEnrollmentRequest(
            pairingCode = payload.pairingCode,
            deviceId = deviceId,
            deviceName = deviceName.ifBlank { "Android Companion" },
            publicKeySpkiBase64 = keyInfo.spkiBase64,
        )

        val response = try {
            transport.pair(candidate.host, candidate.port, pin, request)
        } catch (pinError: PinMismatchException) {
            val mismatchMessage = pinError.message ?: appText.get(R.string.bridge_error_cert_pin_mismatch)
            _connectionState.value = ConnectionState.AuthRejected(
                kind = AuthRejectionKind.CERTIFICATE_PIN_MISMATCH,
                reason = mismatchMessage,
                lastUpdatedAtEpochMs = cachedLastSyncedAt(),
            )
            return PairingFlowResult.Failed(mismatchMessage)
        } catch (ioError: IOException) {
            _connectionState.value = ConnectionState.Offline(
                lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = ioError.message,
            )
            return PairingFlowResult.Failed(
                appText.get(R.string.bridge_error_tls_connect_failed, ioError.message.orEmpty()),
            )
        }

        val pairResult = response.pairResult
        if (!response.ok || pairResult == null || !pairResult.succeeded) {
            val reason = pairResult?.reason ?: response.reason
            val message = when (reason) {
                "pairing-token-expired" -> appText.get(R.string.pairing_error_expired)
                "pairing-token-used" -> appText.get(R.string.bridge_pair_token_used)
                "pairing-token-invalid" -> appText.get(R.string.bridge_pair_token_invalid)
                "pairing-session-missing" -> appText.get(R.string.bridge_pair_session_missing)
                "listening-is-off" -> appText.get(R.string.bridge_pair_listening_off)
                else -> appText.get(R.string.bridge_pair_rejected, reason)
            }
            return PairingFlowResult.Failed(message)
        }

        val newProfile = BridgeProfile(
            schemaVersion = 1,
            deviceId = deviceId,
            deviceName = deviceName.ifBlank { "Android Companion" },
            keyFingerprint = keyInfo.spkiSha256Fingerprint,
            endpoint = endpointConfig,
            pinnedCertSha256 = payload.certSha256Fingerprint,
            pinnedSpkiSha256 = payload.spkiSha256Fingerprint,
            enrolledAtEpochMs = clockMs(),
            revoked = false,
            revokedReason = null,
            lastStreamSeq = 0L,
        )
        profileStore.save(newProfile)
        currentCandidate = candidate
        restartConnectionLoop()
        return PairingFlowResult.Paired(newProfile, candidate.kind)
    }

    suspend fun unpair() {
        currentCandidate = null
        profileStore.clear()
        runCatching { keyProvider.deleteKeyPair() }
        _connectionState.value = ConnectionState.Unpaired
        restartConnectionLoop()
    }

    suspend fun sendCommand(
        verb: String,
        args: Map<String, String> = emptyMap(),
        doubleConfirmation: DoubleConfirmationProof? = null,
    ): BridgeCommandOutcome {
        if (BridgeRequestSigner.isForbiddenSetupVerb(verb)) {
            return BridgeCommandOutcome.MissingGrant(
                verb = verb,
                reason = appText.get(R.string.bridge_auth_setup_local_only),
                httpEquivalentCode = 403,
            )
        }
        val activeProfile = profileStore.profile.value ?: return BridgeCommandOutcome.Offline(
            reason = OfflineReason.UNPAIRED,
            detail = appText.get(R.string.bridge_error_pair_before_commands),
        )
        if (activeProfile.revoked) {
            return BridgeCommandOutcome.AuthRejected(
                kind = AuthRejectionKind.REVOKED_DEVICE,
                reason = activeProfile.revokedReason ?: appText.get(R.string.bridge_error_device_revoked),
                httpEquivalentCode = 401,
            )
        }

        val candidate = currentCandidate ?: run {
            when (val selected = endpointSelector.selectEndpoint(activeProfile.endpoint, networkProvider.currentEnvironment())) {
                is EndpointSelection.Selected -> selected.candidate.also { currentCandidate = it }
                is EndpointSelection.Offline -> {
                    _connectionState.value = ConnectionState.Offline(
                        lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                        reason = selected.reason,
                        detail = selected.detail,
                    )
                    return BridgeCommandOutcome.Offline(selected.reason, selected.detail)
                }
            }
        }

        val signed = try {
            BridgeRequestSigner.signCommand(
                deviceId = activeProfile.deviceId,
                verb = verb,
                args = args,
                keyProvider = keyProvider,
                nowEpochMs = clockMs(),
                doubleConfirmation = doubleConfirmation,
            )
        } catch (sec: SecurityException) {
            return BridgeCommandOutcome.MissingGrant(
                verb,
                sec.message ?: appText.get(R.string.bridge_error_request_rejected_locally),
                403,
            )
        }

        val pin = BridgeCertificatePin(activeProfile.pinnedCertSha256, activeProfile.pinnedSpkiSha256)
        val response = try {
            transport.sendCommand(candidate.host, candidate.port, pin, signed)
        } catch (pinErr: PinMismatchException) {
            currentCandidate = null
            val mismatchMessage = pinErr.message ?: appText.get(R.string.bridge_error_cert_pin_mismatch)
            _connectionState.value = ConnectionState.AuthRejected(
                kind = AuthRejectionKind.CERTIFICATE_PIN_MISMATCH,
                reason = mismatchMessage,
                lastUpdatedAtEpochMs = cachedLastSyncedAt(),
            )
            return BridgeCommandOutcome.AuthRejected(
                kind = AuthRejectionKind.CERTIFICATE_PIN_MISMATCH,
                reason = mismatchMessage,
                httpEquivalentCode = 401,
            )
        } catch (ioErr: IOException) {
            currentCandidate = null
            _connectionState.value = ConnectionState.Offline(
                lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                detail = ioErr.message,
            )
            return BridgeCommandOutcome.Offline(OfflineReason.BRIDGE_OFF_OR_UNREACHABLE, ioErr.message)
        }

        val outcome = BridgeAuthClassifier.toCommandOutcome(verb, response, appText)
        if (outcome is BridgeCommandOutcome.AuthRejected) {
            profileStore.markRevoked(outcome.reason)
            currentCandidate = null
            _connectionState.value = ConnectionState.AuthRejected(
                kind = outcome.kind,
                reason = outcome.reason,
                lastUpdatedAtEpochMs = cachedLastSyncedAt(),
            )
        }
        return outcome
    }

    override suspend fun deliver(item: OfflineCaptureQueueItem): CaptureDeliveryResult {
        val mapped = VoiceBridgeDeliveryMapper.buildArgs(
            item,
            pin = item.pin,
            taskType = VoiceTaskType.values().firstOrNull { it.wireName == item.taskTypeWireName },
            language = VoiceLanguage.values().firstOrNull { it.bcp47Tag != null && it.bcp47Tag == item.languageTag },
        )
            ?: return CaptureDeliveryResult.Failed(appText.get(R.string.bridge_voice_spooled_drive_attachments))
        return when (val outcome = sendCommand("voice task", mapped.args)) {
            is BridgeCommandOutcome.Done -> {
                if (mapped.expectsAttachmentAck && !VoiceBridgeTicketIdParser.isAttachmentAcknowledged(outcome.dataJson)) {
                    CaptureDeliveryResult.Failed(appText.get(R.string.bridge_voice_spooled_drive_audio))
                } else {
                    val ticketIds = VoiceBridgeTicketIdParser.extractTicketIds(outcome.dataJson)
                    if (ticketIds.isNotEmpty()) {
                        CaptureDeliveryResult.Filed(ticketIds)
                    } else {
                        CaptureDeliveryResult.Sent(outcome.requestId)
                    }
                }
            }
            is BridgeCommandOutcome.AuthRejected -> CaptureDeliveryResult.Failed(outcome.reason)
            is BridgeCommandOutcome.MissingGrant -> CaptureDeliveryResult.Failed(outcome.reason)
            is BridgeCommandOutcome.Offline -> CaptureDeliveryResult.Failed(appText.get(R.string.bridge_voice_offline_kept_in_queue))
            is BridgeCommandOutcome.BridgeError -> CaptureDeliveryResult.Failed(outcome.reason)
        }
    }

    suspend fun runSingleSyncCycle(): Boolean {
        lastCycleReachedSubscribed = false
        val activeProfile = profileStore.load() ?: run {
            _connectionState.value = ConnectionState.Unpaired
            return false
        }
        if (activeProfile.revoked) {
            _connectionState.value = ConnectionState.AuthRejected(
                kind = AuthRejectionKind.REVOKED_DEVICE,
                reason = activeProfile.revokedReason ?: appText.get(R.string.bridge_error_device_revoked),
                lastUpdatedAtEpochMs = cachedLastSyncedAt(),
            )
            return false
        }

        val selection = endpointSelector.selectEndpoint(activeProfile.endpoint, networkProvider.currentEnvironment())
        val candidate = when (selection) {
            is EndpointSelection.Selected -> selection.candidate
            is EndpointSelection.Offline -> {
                currentCandidate = null
                _connectionState.value = ConnectionState.Offline(
                    lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                    reason = selection.reason,
                    detail = selection.detail,
                )
                return true
            }
        }

        currentCandidate = candidate
        _connectionState.value = ConnectionState.Connecting(candidate.kind, cachedLastSyncedAt())
        val pin = BridgeCertificatePin(activeProfile.pinnedCertSha256, activeProfile.pinnedSpkiSha256)
        val auth = BridgeRequestSigner.signCommand(
            deviceId = activeProfile.deviceId,
            verb = "status",
            args = emptyMap(),
            keyProvider = keyProvider,
            nowEpochMs = clockMs(),
        )
        val subscribe = WireStreamSubscribeRequest(
            auth = auth,
            topics = DEFAULT_TOPICS,
            sinceSeq = activeProfile.lastStreamSeq.takeIf { it > 0L },
            compression = WireCompression.GZIP.wireName,
        )

        var shouldContinueLoop = true
        var receivedTerminalFrame = false
        try {
            transport.openStream(candidate.host, candidate.port, pin, subscribe) { frame ->
                val normalizedType = frame.type.lowercase()
                when {
                    normalizedType == "subscribed" -> {
                        lastCycleReachedSubscribed = true
                        if (activeProfile.lastStreamSeq == 0L) {
                            frame.latestSeq?.takeIf { it > 0L }?.let { profileStore.updateLastStreamSeq(it) }
                        }
                        _connectionState.value = ConnectionState.Connected(
                            endpointKind = candidate.kind,
                            host = candidate.host,
                            port = candidate.port,
                            lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                        )
                        if (snapshotCache.state.value.snapshot == null) {
                            refreshSnapshotViaCommands()
                            if (profileStore.profile.value != null) {
                                _connectionState.value = ConnectionState.Connected(
                                    endpointKind = candidate.kind,
                                    host = candidate.host,
                                    port = candidate.port,
                                    lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                                )
                            }
                        }
                        val flushed = captureFlushMutex.withLock { queueFlusher.flushPending() }
                        if (flushed.succeeded > 0) {
                            refreshSnapshotViaCommands()
                        }
                    }

                    normalizedType == "event" -> {
                        val event = frame.event ?: return@openStream
                        val current = snapshotCache.state.value.snapshot
                        val next = BridgeDeltaReducer.applyStreamEvent(current, event, clockMs())
                        if (next != null) {
                            snapshotCache.save(next)
                            _connectionState.value = ConnectionState.Connected(
                                endpointKind = candidate.kind,
                                host = candidate.host,
                                port = candidate.port,
                                lastUpdatedAtEpochMs = next.lastSyncedAtEpochMs,
                            )
                        }
                        if (event.seq > 0L) {
                            profileStore.updateLastStreamSeq(event.seq)
                        }
                        _streamEvents.tryEmit(event)
                    }

                    normalizedType == "resync.required" -> {
                        refreshSnapshotViaCommands()
                        frame.latestSeq?.takeIf { it > 0L }?.let { profileStore.updateLastStreamSeq(it) }
                    }

                    normalizedType == "disconnected" || (normalizedType.isBlank() && !frame.outcome.isNullOrBlank()) -> {
                        receivedTerminalFrame = true
                        val reason = frame.reason.orEmpty()
                        val outcome = frame.outcome?.takeIf { it.isNotBlank() } ?: "not-permitted"
                        val classification = BridgeAuthClassifier.classify(outcome, reason, appText)
                        if (classification.mustMarkRevoked) {
                            profileStore.markRevoked(classification.userMessage)
                            currentCandidate = null
                            _connectionState.value = ConnectionState.AuthRejected(
                                kind = classification.rejectionKind ?: AuthRejectionKind.REVOKED_DEVICE,
                                reason = classification.userMessage,
                                lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                            )
                            shouldContinueLoop = false
                        } else if (classification.action == AuthHandlingAction.MISSING_GRANT) {
                            currentCandidate = null
                            _connectionState.value = ConnectionState.AuthRejected(
                                kind = AuthRejectionKind.MISSING_GRANT,
                                reason = classification.userMessage,
                                lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                            )
                            shouldContinueLoop = false
                        } else {
                            currentCandidate = null
                            _connectionState.value = ConnectionState.Offline(
                                lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                                reason = OfflineReason.BRIDGE_OFF_OR_UNREACHABLE,
                                detail = classification.userMessage.ifBlank {
                                    reason.ifBlank { appText.get(R.string.bridge_stream_remote_disconnected) }
                                },
                            )
                        }
                    }
                }
            }
            if (!receivedTerminalFrame && profileStore.profile.value != null) {
                currentCandidate = null
                _connectionState.value = ConnectionState.Offline(
                    lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                    reason = OfflineReason.STREAM_DROPPED,
                    detail = appText.get(R.string.bridge_stream_server_closed),
                )
            }
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (pinErr: PinMismatchException) {
            currentCandidate = null
            if (profileStore.profile.value != null) {
                _connectionState.value = ConnectionState.AuthRejected(
                    kind = AuthRejectionKind.CERTIFICATE_PIN_MISMATCH,
                    reason = pinErr.message ?: appText.get(R.string.bridge_error_cert_pin_mismatch),
                    lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                )
            }
            shouldContinueLoop = false
        } catch (ioErr: IOException) {
            currentCandidate = null
            if (profileStore.profile.value != null) {
                _connectionState.value = ConnectionState.Offline(
                    lastUpdatedAtEpochMs = cachedLastSyncedAt(),
                    reason = OfflineReason.STREAM_DROPPED,
                    detail = ioErr.message,
                )
            }
        }
        return shouldContinueLoop
    }

    suspend fun flushPendingCapturesNow(): OfflineQueueFlusher.FlushSummary {
        if (_connectionState.value !is ConnectionState.Connected) {
            return OfflineQueueFlusher.FlushSummary(0, 0, 0)
        }
        return captureFlushMutex.withLock {
            val summary = queueFlusher.flushPending()
            if (summary.succeeded > 0) {
                refreshSnapshotViaCommands()
            }
            summary
        }
    }

    suspend fun refreshSnapshotNow() {
        val activeProfile = profileStore.profile.value ?: return
        if (activeProfile.revoked) return
        if (_connectionState.value !is ConnectionState.Connected) return
        refreshSnapshotViaCommands()
    }

    private suspend fun refreshSnapshotViaCommands() {
        val summaryOutcome = sendCommand("dashboard summary")
        if (summaryOutcome is BridgeCommandOutcome.Done && !summaryOutcome.dataJson.isNullOrBlank()) {
            val next = BridgeDeltaReducer.applyDashboardSummary(
                snapshotCache.state.value.snapshot,
                summaryOutcome.dataJson,
                clockMs(),
            )
            snapshotCache.save(next)
        }
        val workersOutcome = sendCommand("workers list")
        if (workersOutcome is BridgeCommandOutcome.Done && !workersOutcome.dataJson.isNullOrBlank()) {
            val next = BridgeDeltaReducer.applyWorkersList(
                snapshotCache.state.value.snapshot,
                workersOutcome.dataJson,
                clockMs(),
            )
            snapshotCache.save(next)
        }
        val triageOutcome = sendCommand("triage list")
        if (triageOutcome is BridgeCommandOutcome.Done && !triageOutcome.dataJson.isNullOrBlank()) {
            val next = BridgeDeltaReducer.applyTriageList(
                snapshotCache.state.value.snapshot,
                triageOutcome.dataJson,
                clockMs(),
            )
            snapshotCache.save(next)
            onTriageDeckJsonReceived?.invoke(triageOutcome.dataJson)
        }
        val nightlyOutcome = sendCommand("report show", mapOf("name" to "nightly"))
        if (nightlyOutcome is BridgeCommandOutcome.Done && !nightlyOutcome.dataJson.isNullOrBlank()) {
            val next = BridgeDeltaReducer.applyNightlyReport(
                snapshotCache.state.value.snapshot,
                nightlyOutcome.dataJson,
                clockMs(),
            )
            snapshotCache.save(next)
        }
    }

    private suspend fun runConnectionLoop() {
        if (preprovisionedProfile != null) {
            val existing = profileStore.load()
            if (existing == null ||
                existing.deviceId != preprovisionedProfile.deviceId ||
                existing.pinnedCertSha256 != preprovisionedProfile.pinnedCertSha256 ||
                existing.endpoint != preprovisionedProfile.endpoint
            ) {
                profileStore.save(preprovisionedProfile)
            }
        }
        var attempt = 0
        var lastEnv = networkProvider.currentEnvironment()
        val scope = activeScope ?: return
        while (scope.isActive) {
            val currentEnv = networkProvider.currentEnvironment()
            if (currentEnv != lastEnv) {
                attempt = 0
                lastEnv = currentEnv
            }
            val shouldContinue = runSingleSyncCycle()
            if (lastCycleReachedSubscribed) {
                attempt = 0
            }
            if (!shouldContinue) {
                wakeSignal.receive()
                attempt = 0
                continue
            }
            val delayMs = backoffPolicy.nextDelayMs(attempt)
            attempt++
            val wokenEarly = withTimeoutOrNull(delayMs) {
                wakeSignal.receive()
                true
            } ?: false
            if (wokenEarly) {
                attempt = 0
            }
        }
    }

    private fun cachedLastSyncedAt(): Long? = snapshotCache.state.value.snapshot?.lastSyncedAtEpochMs

    companion object {
        val DEFAULT_TOPICS: List<String> = listOf(
            "portfolio",
            "queues",
            "workers",
            "terminal",
            "alerts",
            "builds",
        )
    }
}
