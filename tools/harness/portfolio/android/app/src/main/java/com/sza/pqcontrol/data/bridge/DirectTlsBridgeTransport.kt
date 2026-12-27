package com.sza.pqcontrol.data.bridge

import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.text.AppText
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import java.io.IOException
import kotlin.coroutines.coroutineContext

interface BridgeTransport {
    suspend fun pair(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        request: WirePairingEnrollmentRequest,
    ): WireResponse

    suspend fun health(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        auth: WireSignedRequest,
    ): WireResponse

    suspend fun sendCommand(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        signed: WireSignedRequest,
    ): WireResponse

    suspend fun openStream(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        subscribeRequest: WireStreamSubscribeRequest,
        onFrame: suspend (WireStreamFrame) -> Unit,
    )
}

/**
 * Direct TLS 1.2/1.3 transport over pinned sockets matching CANONR-0943 RemoteBridgeServer.
 */
class DirectTlsBridgeTransport(
    private val appText: AppText,
    private val connectTimeoutMs: Int = DEFAULT_CONNECT_TIMEOUT_MS,
    private val requestReadTimeoutMs: Int = DEFAULT_READ_TIMEOUT_MS,
    private val streamReadTimeoutMs: Int = DEFAULT_STREAM_TIMEOUT_MS,
    private val compression: WireCompression = WireCompression.GZIP,
) : BridgeTransport {
    private val wireJson = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
    }

    override suspend fun pair(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        request: WirePairingEnrollmentRequest,
    ): WireResponse = exchange(
        host = host,
        port = port,
        pin = pin,
        wireRequest = WireRequest(
            v = 1,
            endpoint = BridgeEndpoints.PAIR,
            pair = request,
        ),
        useCompression = WireCompression.NONE,
    )

    override suspend fun health(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        auth: WireSignedRequest,
    ): WireResponse = exchange(
        host = host,
        port = port,
        pin = pin,
        wireRequest = WireRequest(
            v = 1,
            endpoint = BridgeEndpoints.HEALTH,
            auth = auth,
        ),
        useCompression = compression,
    )

    override suspend fun sendCommand(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        signed: WireSignedRequest,
    ): WireResponse = exchange(
        host = host,
        port = port,
        pin = pin,
        wireRequest = WireRequest(
            v = 1,
            endpoint = BridgeEndpoints.COMMAND,
            command = signed,
        ),
        useCompression = compression,
    )

    override suspend fun openStream(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        subscribeRequest: WireStreamSubscribeRequest,
        onFrame: suspend (WireStreamFrame) -> Unit,
    ) = withContext(Dispatchers.IO) {
        val socket = PinnedTlsSocketFactory.connectPinnedSocket(
            host = host,
            port = port,
            pin = pin,
            connectTimeoutMs = connectTimeoutMs,
            readTimeoutMs = streamReadTimeoutMs,
            appText = appText,
        )
        val cancelHandle = coroutineContext[Job]?.invokeOnCompletion {
            runCatching { socket.close() }
        }
        try {
            socket.use { ssl ->
                val output = ssl.outputStream
                val input = ssl.inputStream
                val requestBytes = wireJson.encodeToString(
                    WireRequest.serializer(),
                    WireRequest(
                        v = 1,
                        endpoint = BridgeEndpoints.STREAM,
                        stream = subscribeRequest,
                    ),
                ).toByteArray(Charsets.UTF_8)
                BridgeWireFraming.writeFrame(output, requestBytes, WireCompression.NONE)

                while (true) {
                    val frameBytes = BridgeWireFraming.readFrame(input) ?: break
                    val text = String(frameBytes.first, Charsets.UTF_8)
                    val frame = wireJson.decodeFromString(WireStreamFrame.serializer(), text)
                    if (frame.type.equals("ping", ignoreCase = true)) {
                        val pong = "{\"type\":\"pong\"}".toByteArray(Charsets.UTF_8)
                        BridgeWireFraming.writeFrame(output, pong, WireCompression.NONE)
                        continue
                    }
                    onFrame(frame)
                    if (frame.type.equals("disconnected", ignoreCase = true) ||
                        (frame.type.isBlank() && !frame.outcome.isNullOrBlank())
                    ) {
                        break
                    }
                }
            }
        } finally {
            cancelHandle?.dispose()
        }
    }

    private suspend fun exchange(
        host: String,
        port: Int,
        pin: BridgeCertificatePin,
        wireRequest: WireRequest,
        useCompression: WireCompression,
    ): WireResponse = withContext(Dispatchers.IO) {
        val socket = PinnedTlsSocketFactory.connectPinnedSocket(
            host = host,
            port = port,
            pin = pin,
            connectTimeoutMs = connectTimeoutMs,
            readTimeoutMs = requestReadTimeoutMs,
            appText = appText,
        )
        socket.use { ssl ->
            val reqBytes = wireJson.encodeToString(WireRequest.serializer(), wireRequest)
                .toByteArray(Charsets.UTF_8)
            BridgeWireFraming.writeFrame(ssl.outputStream, reqBytes, useCompression)
            val reply = BridgeWireFraming.readFrame(ssl.inputStream)
                ?: throw IOException(appText.get(R.string.bridge_tls_closed_without_reply))
            wireJson.decodeFromString(WireResponse.serializer(), String(reply.first, Charsets.UTF_8))
        }
    }

    companion object {
        const val DEFAULT_CONNECT_TIMEOUT_MS = 4000
        const val DEFAULT_READ_TIMEOUT_MS = 15000
        const val DEFAULT_STREAM_TIMEOUT_MS = 45000
    }
}
