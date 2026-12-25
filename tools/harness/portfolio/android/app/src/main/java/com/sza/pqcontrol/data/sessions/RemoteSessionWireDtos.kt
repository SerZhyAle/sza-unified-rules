package com.sza.pqcontrol.data.sessions

import com.sza.pqcontrol.domain.sessions.DesktopSessionState
import com.sza.pqcontrol.domain.sessions.LiveDesktopSession
import com.sza.pqcontrol.domain.sessions.RemoteAgentRuntime
import kotlinx.serialization.Serializable

@Serializable
data class WireDesktopSessionDto(
    val id: String = "",
    val project: String = "",
    val ticket: String = "",
    val runtime: String = "",
    val preset: String = "",
    val title: String = "",
    val sessionType: String = "",
    val state: String = "",
    val waiting: Boolean = false,
    val columns: Int = 0,
    val rows: Int = 0,
    val processId: Int = 0,
    val exitCode: Int? = null,
    val latestSequence: Long = 0L,
    val updatedAtUtc: String = "",
) {
    fun toDomain(): LiveDesktopSession {
        val resolvedState = DesktopSessionState.fromWire(state, waiting)
        return LiveDesktopSession(
            sessionId = id,
            projectKey = project,
            ticketId = ticket,
            runtime = RemoteAgentRuntime.fromWire(runtime),
            runtimeLabel = runtime,
            workflowPreset = preset,
            title = title,
            sessionType = sessionType,
            state = resolvedState,
            isWaitingForInput = resolvedState.isAmberWaiting,
            columns = columns,
            rows = rows,
            processId = processId,
            exitCode = exitCode,
            latestSequence = latestSequence,
            updatedAtUtc = updatedAtUtc,
        )
    }
}

@Serializable
data class WireSessionsListPayload(
    val count: Int = 0,
    val waitingCount: Int = 0,
    val sessions: List<WireDesktopSessionDto> = emptyList(),
)

@Serializable
data class WireSessionCatchUpChunkDto(
    val seq: Long = 0L,
    val timestampUtc: String = "",
    val text: String = "",
)

@Serializable
data class WireSessionAttachPayload(
    val id: String = "",
    val project: String = "",
    val ticket: String = "",
    val runtime: String = "",
    val preset: String = "",
    val title: String = "",
    val sessionType: String = "",
    val state: String = "",
    val waiting: Boolean = false,
    val columns: Int = 0,
    val rows: Int = 0,
    val processId: Int = 0,
    val exitCode: Int? = null,
    val sinceSeq: Long = 0L,
    val oldestSequence: Long = 0L,
    val latestSequence: Long = 0L,
    val resyncRequired: Boolean = false,
    val truncated: Boolean = false,
    val chunks: List<WireSessionCatchUpChunkDto> = emptyList(),
) {
    fun toDomainSession(): LiveDesktopSession {
        val resolvedState = DesktopSessionState.fromWire(state, waiting)
        return LiveDesktopSession(
            sessionId = id,
            projectKey = project,
            ticketId = ticket,
            runtime = RemoteAgentRuntime.fromWire(runtime),
            runtimeLabel = runtime,
            workflowPreset = preset,
            title = title,
            sessionType = sessionType,
            state = resolvedState,
            isWaitingForInput = resolvedState.isAmberWaiting,
            columns = columns,
            rows = rows,
            processId = processId,
            exitCode = exitCode,
            latestSequence = latestSequence,
            updatedAtUtc = "",
        )
    }
}

@Serializable
data class WireSessionLaunchPayload(
    val id: String = "",
    val sessionId: String = "",
    val project: String = "",
    val ticket: String = "",
    val runtime: String = "",
    val preset: String = "",
    val title: String = "",
    val sessionType: String = "",
    val state: String = "",
    val waiting: Boolean = false,
    val latestSequence: Long = 0L,
    val updatedAtUtc: String = "",
) {
    fun resolvedId(): String = id.ifBlank { sessionId }

    fun toDomain(fallbackProject: String, fallbackRuntime: RemoteAgentRuntime): LiveDesktopSession {
        val resolvedState = DesktopSessionState.fromWire(state.ifBlank { "starting" }, waiting)
        val parsedRuntime = RemoteAgentRuntime.fromWire(runtime) ?: fallbackRuntime
        return LiveDesktopSession(
            sessionId = resolvedId(),
            projectKey = project.ifBlank { fallbackProject },
            ticketId = ticket,
            runtime = parsedRuntime,
            runtimeLabel = runtime.ifBlank { parsedRuntime.wireName },
            workflowPreset = preset,
            title = title,
            sessionType = sessionType,
            state = resolvedState,
            isWaitingForInput = resolvedState.isAmberWaiting,
            latestSequence = latestSequence,
            updatedAtUtc = updatedAtUtc,
        )
    }
}

@Serializable
data class WireTerminalSnapshotEvent(
    val sessionId: String = "",
    val project: String = "",
    val sessionType: String = "",
    val title: String = "",
    val state: String = "",
    val columns: Int = 0,
    val rows: Int = 0,
    val processId: Int = 0,
    val exitCode: Int? = null,
    val latestSequence: Long = 0L,
    val recentChunkCount: Int = 0,
)

@Serializable
data class WireTerminalOutputEvent(
    val sessionId: String = "",
    val firstSequence: Long = 0L,
    val lastSequence: Long = 0L,
    val chunkCount: Int = 0,
    val byteCount: Int = 0,
    val text: String = "",
)

@Serializable
data class WireTerminalStateEvent(
    val sessionId: String = "",
    val sequence: Long = 0L,
    val previousState: String = "",
    val state: String = "",
    val exitCode: Int? = null,
    val reason: String = "",
)

@Serializable
data class WireTerminalResizedEvent(
    val sessionId: String = "",
    val sequence: Long = 0L,
    val columns: Int = 0,
    val rows: Int = 0,
)
