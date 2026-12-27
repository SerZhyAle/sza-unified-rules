package com.sza.pqcontrol.domain.notifications

import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.bridge.WireStreamEvent
import com.sza.pqcontrol.domain.build.BuildReadyEvent
import com.sza.pqcontrol.domain.model.NightlyHealthStatus
import com.sza.pqcontrol.domain.model.PortfolioSnapshot
import com.sza.pqcontrol.domain.model.ProviderPoolStatus
import com.sza.pqcontrol.domain.text.AppText
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull

/**
 * Pure classifiers covering all 7 smart notification channels (CANONR-1030).
 */
object AlertClassifier {
    private val json = Json { ignoreUnknownKeys = true }
    private val stalledLevels = setOf("warning", "danger", "quiet", "thrash", "stalled")

    fun classifySnapshotTransition(
        previous: PortfolioSnapshot?,
        current: PortfolioSnapshot,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> = buildList {
        addAll(classifyRedNightly(previous, current, nowEpochMs, appText))
        addAll(classifyStalledWorkers(previous, current, nowEpochMs, appText))
        addAll(classifyProviderLimits(previous, current, nowEpochMs, appText))
        addAll(classifyOwnerQuestionsAndApprovals(previous, current, nowEpochMs, appText))
    }

    fun classifyRedNightly(
        previous: PortfolioSnapshot?,
        current: PortfolioSnapshot,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> {
        val prevByRepo = previous?.nightlyHealth?.associateBy { it.projectKey.lowercase() }.orEmpty()
        return current.nightlyHealth.mapNotNull { dot ->
            if (dot.status != NightlyHealthStatus.RED) return@mapNotNull null
            val prev = prevByRepo[dot.projectKey.lowercase()]
            val turnedRed = prev == null || prev.status != NightlyHealthStatus.RED || dot.failureCount > prev.failureCount
            if (!turnedRed) return@mapNotNull null
            val runStamp = dot.lastRunAtEpochMs ?: 0L
            val dedupKey = "red_nightly:${dot.projectKey.lowercase()}:$runStamp:${dot.failureCount}"
            val body = if (dot.failureCount > 0) {
                appText.get(R.string.alert_red_nightly_body_count, dot.projectKey, dot.failureCount)
            } else {
                appText.get(R.string.alert_red_nightly_body, dot.projectKey)
            }
            AlertCandidate(
                channel = AlertChannel.RED_NIGHTLY,
                dedupKey = dedupKey,
                title = appText.get(R.string.alert_red_nightly_title, dot.projectKey),
                body = body,
                deepLink = AlertDeepLink.NightlyHealth(projectKey = dot.projectKey),
                createdAtEpochMs = nowEpochMs,
                notificationId = stableNotificationId(AlertChannel.RED_NIGHTLY, dedupKey),
            )
        }
    }

    fun classifyStalledWorkers(
        previous: PortfolioSnapshot?,
        current: PortfolioSnapshot,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> {
        val prevBySlot = previous?.workers?.associateBy { it.slotId }.orEmpty()
        return current.workers.mapNotNull { worker ->
            if (!worker.isStalled) return@mapNotNull null
            val prev = prevBySlot[worker.slotId]
            val newlyStalled = prev == null || !prev.isStalled || prev.ticketId != worker.ticketId
            if (!newlyStalled) return@mapNotNull null
            val dedupKey = "stalled_worker:${worker.slotId}:${worker.ticketId.lowercase()}"
            val detail = worker.lastStepLine.takeIf { it.isNotBlank() }
                ?: appText.get(R.string.alert_stalled_worker_body_default, worker.projectKey, worker.ticketId)
            AlertCandidate(
                channel = AlertChannel.STALLED_WORKERS,
                dedupKey = dedupKey,
                title = appText.get(R.string.alert_stalled_worker_title, worker.slotId),
                body = detail,
                deepLink = AlertDeepLink.LiveWorkers(
                    slotId = worker.slotId,
                    projectKey = worker.projectKey.takeIf { it.isNotBlank() },
                ),
                createdAtEpochMs = nowEpochMs,
                notificationId = stableNotificationId(AlertChannel.STALLED_WORKERS, dedupKey),
            )
        }
    }

    fun classifyStalledWorkersFromStreamEvent(
        event: WireStreamEvent,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> {
        if (!event.eventType.trim().equals("alerts.updated", ignoreCase = true)) {
            return emptyList()
        }
        val obj = parseObject(event.dataJson) ?: return emptyList()
        val changes = obj["changes"] as? JsonArray ?: return emptyList()
        return changes.mapNotNull { item ->
            val change = item as? JsonObject ?: return@mapNotNull null
            val level = (change.stringField("level") ?: change.stringField("alertLevel"))
                ?.trim()
                ?.lowercase()
                .orEmpty()
            if (level !in stalledLevels) return@mapNotNull null
            val slotId = change.stringField("slot")
                ?: change.intField("slot")?.toString()
                ?: change.stringField("slotId")
                ?: event.entityId
                ?: "unknown"
            val projectKey = change.stringField("repo")
                ?: change.stringField("projectKey")
                ?: event.projectKey
            val ticketId = change.stringField("ticketId").orEmpty()
            val levelLabel = when (level) {
                "danger", "thrash" -> appText.get(R.string.alert_worker_level_danger)
                "warning", "quiet", "stalled" -> appText.get(R.string.alert_worker_level_quiet)
                else -> appText.get(R.string.alert_worker_level_warning)
            }
            val reason = change.stringField("reason")
                ?: change.stringField("alertReason")
                ?: appText.get(R.string.alert_worker_stream_body_default, levelLabel)
            val dedupKey = "stalled_worker_evt:$slotId:${ticketId.lowercase()}:$level"
            AlertCandidate(
                channel = AlertChannel.STALLED_WORKERS,
                dedupKey = dedupKey,
                title = appText.get(R.string.alert_worker_stream_title, levelLabel, slotId),
                body = reason,
                deepLink = AlertDeepLink.LiveWorkers(
                    slotId = slotId,
                    projectKey = projectKey?.takeIf { it.isNotBlank() },
                ),
                createdAtEpochMs = nowEpochMs,
                notificationId = stableNotificationId(AlertChannel.STALLED_WORKERS, dedupKey),
            )
        }
    }

    fun classifyProviderLimits(
        previous: PortfolioSnapshot?,
        current: PortfolioSnapshot,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> {
        val prevByPool = previous?.providerLimits
            ?.associateBy { "${it.provider.lowercase()}|${it.pool.lowercase()}" }
            .orEmpty()
        return current.providerLimits.mapNotNull { hold ->
            if (hold.status != ProviderPoolStatus.LIMIT_HELD) return@mapNotNull null
            val poolKey = "${hold.provider.lowercase()}|${hold.pool.lowercase()}"
            val prev = prevByPool[poolKey]
            val newlyLimited = prev == null || prev.status != ProviderPoolStatus.LIMIT_HELD
            if (!newlyLimited) return@mapNotNull null
            val resetToken = hold.resetAtEpochMs ?: 0L
            val dedupKey = "provider_limit:$poolKey:$resetToken"
            val body = hold.reason?.takeIf { it.isNotBlank() }
                ?: appText.get(R.string.alert_provider_limit_body_default, hold.pool)
            AlertCandidate(
                channel = AlertChannel.PROVIDER_LIMITS,
                dedupKey = dedupKey,
                title = appText.get(R.string.alert_provider_limit_title, hold.provider),
                body = body,
                deepLink = AlertDeepLink.ProviderLimits(
                    provider = hold.provider,
                    pool = hold.pool,
                ),
                createdAtEpochMs = nowEpochMs,
                notificationId = stableNotificationId(AlertChannel.PROVIDER_LIMITS, dedupKey),
            )
        }
    }

    /**
     * Parses CANONR-1059's `report show` (`name=daily-watch`) payload matching
     * RemoteTriageAndReaderService.cs categories[*].alerts[*].
     */
    fun classifyStoreCrashAlerts(
        dailyWatchJson: String,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> {
        val obj = parseObject(dailyWatchJson) ?: return emptyList()
        val categories = obj["categories"] as? JsonArray ?: return emptyList()
        val candidates = mutableListOf<AlertCandidate>()
        for (catElement in categories) {
            val catObj = catElement as? JsonObject ?: continue
            val categoryName = catObj.stringField("category").orEmpty()
            val alerts = catObj["alerts"] as? JsonArray ?: continue
            for (alertElement in alerts) {
                val alertObj = alertElement as? JsonObject ?: continue
                val severity = alertObj.stringField("severity")?.trim()?.lowercase().orEmpty()
                if (severity != "critical" && severity != "warning") continue
                val title = alertObj.stringField("title")?.trim().orEmpty()
                val detail = alertObj.stringField("detail")?.trim().orEmpty()
                val sourceFeed = alertObj.stringField("sourceFeed")?.trim().orEmpty()
                val combined = "$categoryName $title $detail $sourceFeed".lowercase()
                val isStoreOrCrash = combined.contains("crash") ||
                    combined.contains("anr") ||
                    combined.contains("vitals") ||
                    combined.contains("store") ||
                    combined.contains("play") ||
                    combined.contains("rating") ||
                    combined.contains("review") ||
                    categoryName.lowercase().contains("crash") ||
                    categoryName.lowercase().contains("store") ||
                    categoryName.lowercase().contains("health")
                if (!isStoreOrCrash) continue

                val repo = alertObj.stringField("repo")?.trim()?.takeIf { it.isNotEmpty() }
                val rawDedup = alertObj.stringField("dedupKey")?.trim()?.takeIf { it.isNotEmpty() }
                    ?: "${repo.orEmpty()}:$title:$severity"
                val dedupKey = "store_crash:${rawDedup.lowercase()}"
                val severityLabel = appText.get(
                    if (severity == "critical") {
                        R.string.alert_store_severity_critical
                    } else {
                        R.string.alert_store_severity_warning
                    },
                )
                val targetLabel = repo ?: appText.get(R.string.alert_store_portfolio_fallback)
                candidates.add(
                    AlertCandidate(
                        channel = AlertChannel.STORE_CRASH_ALERTS,
                        dedupKey = dedupKey,
                        title = if (title.isNotEmpty()) title else appText.get(R.string.alert_store_title_default, targetLabel),
                        body = detail.ifEmpty { appText.get(R.string.alert_store_body_default, severityLabel) },
                        deepLink = AlertDeepLink.StoreCrashReport(
                            projectKey = repo,
                            dedupKey = rawDedup,
                        ),
                        createdAtEpochMs = nowEpochMs,
                        notificationId = stableNotificationId(AlertChannel.STORE_CRASH_ALERTS, dedupKey),
                    ),
                )
            }
        }
        return candidates
    }

    fun classifyStoreCrashStreamEvent(
        event: WireStreamEvent,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> {
        val type = event.eventType.trim().lowercase()
        if (type != "daily-watch.alert" && type != "store.crash" && type != "alerts.store-crash") {
            return emptyList()
        }
        val obj = parseObject(event.dataJson) ?: return emptyList()
        val severity = obj.stringField("severity")?.trim()?.lowercase() ?: "critical"
        if (severity != "critical" && severity != "warning") return emptyList()
        val repo = (obj.stringField("repo") ?: obj.stringField("projectKey") ?: event.projectKey)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        val severityLabel = appText.get(
            if (severity == "critical") {
                R.string.alert_store_severity_critical_gen
            } else {
                R.string.alert_store_severity_warning_gen
            },
        )
        val targetLabel = repo ?: appText.get(R.string.alert_store_portfolio_fallback)
        val title = obj.stringField("title")?.trim()?.takeIf { it.isNotEmpty() }
            ?: appText.get(R.string.alert_store_stream_title_default, targetLabel)
        val detail = obj.stringField("detail")?.trim()?.takeIf { it.isNotEmpty() }
            ?: appText.get(R.string.alert_store_stream_body_default, severityLabel)
        val rawDedup = obj.stringField("dedupKey")?.trim()?.takeIf { it.isNotEmpty() }
            ?: event.entityId?.takeIf { it.isNotBlank() }
            ?: "${repo.orEmpty()}:$title"
        val dedupKey = "store_crash:${rawDedup.lowercase()}"
        return listOf(
            AlertCandidate(
                channel = AlertChannel.STORE_CRASH_ALERTS,
                dedupKey = dedupKey,
                title = title,
                body = detail,
                deepLink = AlertDeepLink.StoreCrashReport(
                    projectKey = repo,
                    dedupKey = rawDedup,
                ),
                createdAtEpochMs = nowEpochMs,
                notificationId = stableNotificationId(AlertChannel.STORE_CRASH_ALERTS, dedupKey),
            ),
        )
    }

    fun classifyBuildReady(
        event: BuildReadyEvent,
        appText: AppText,
    ): AlertCandidate {
        val dedupKey = "build_ready:${event.projectKey.lowercase()}:${event.buildId}:${event.verifiedSha256.take(12)}"
        return AlertCandidate(
            channel = AlertChannel.BUILD_READY,
            dedupKey = dedupKey,
            title = appText.get(R.string.alert_build_ready_title, event.projectName),
            body = appText.get(R.string.alert_build_ready_body, event.version),
            deepLink = AlertDeepLink.InstallBuildSheet(
                projectKey = event.projectKey,
                buildId = event.buildId,
            ),
            createdAtEpochMs = event.readyAtEpochMs,
            notificationId = stableNotificationId(AlertChannel.BUILD_READY, dedupKey),
        )
    }

    fun classifySessionWaitingReply(
        event: WireStreamEvent,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> {
        val type = event.eventType.trim().lowercase()
        if (type != "terminal.state" && type != "session.waiting" && type != "sessions.delta") {
            return emptyList()
        }
        val obj = parseObject(event.dataJson) ?: return emptyList()
        val waitingFlag = obj.boolField("waiting") == true
        val state = obj.stringField("state")?.trim()?.lowercase().orEmpty()
        val reason = obj.stringField("reason")?.trim().orEmpty()
        val isWaiting = type == "session.waiting" ||
            waitingFlag ||
            state == "waiting" ||
            state == "waiting_for_input" ||
            reason.contains("waiting", ignoreCase = true)
        if (!isWaiting) return emptyList()

        val sessionId = obj.stringField("sessionId")?.trim()?.takeIf { it.isNotEmpty() }
            ?: event.entityId?.trim()?.takeIf { it.isNotEmpty() }
            ?: return emptyList()
        val projectKey = (obj.stringField("projectKey") ?: obj.stringField("repo") ?: event.projectKey)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        val seq = obj.stringField("sequence") ?: event.seq.toString()
        val dedupKey = "session_waiting:$sessionId:$seq"
        val title = if (projectKey != null) {
            appText.get(R.string.alert_session_waiting_title_project, projectKey)
        } else {
            appText.get(R.string.alert_session_waiting_title)
        }
        return listOf(
            AlertCandidate(
                channel = AlertChannel.SESSION_WAITING_REPLY,
                dedupKey = dedupKey,
                title = title,
                body = reason.ifEmpty { appText.get(R.string.alert_session_waiting_body_interactive, sessionId) },
                deepLink = AlertDeepLink.RemoteSessionWaiting(
                    sessionId = sessionId,
                    projectKey = projectKey,
                ),
                createdAtEpochMs = nowEpochMs,
                notificationId = stableNotificationId(AlertChannel.SESSION_WAITING_REPLY, dedupKey),
            ),
        )
    }

    fun classifySessionWaitingFromListJson(
        sessionsJson: String,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> {
        val obj = parseObject(sessionsJson) ?: return emptyList()
        val sessions = (obj["sessions"] ?: obj["items"]) as? JsonArray ?: return emptyList()
        return sessions.mapNotNull { element ->
            val sessionObj = element as? JsonObject ?: return@mapNotNull null
            val waiting = sessionObj.boolField("waiting") == true ||
                sessionObj.stringField("state")?.trim()?.lowercase() in setOf("waiting", "waiting_for_input")
            if (!waiting) return@mapNotNull null
            val sessionId = sessionObj.stringField("sessionId")?.trim()?.takeIf { it.isNotEmpty() }
                ?: sessionObj.stringField("id")?.trim()?.takeIf { it.isNotEmpty() }
                ?: return@mapNotNull null
            val projectKey = (sessionObj.stringField("projectKey") ?: sessionObj.stringField("repo"))
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
            val label = sessionObj.stringField("title")?.trim()?.takeIf { it.isNotEmpty() }
                ?: sessionObj.stringField("promptPreview")?.trim()?.takeIf { it.isNotEmpty() }
                ?: appText.get(R.string.alert_session_waiting_body_list, sessionId)
            val seqToken = sessionObj.stringField("latestSequence")
                ?: sessionObj.intField("latestSequence")?.toString()
                ?: "0"
            val dedupKey = "session_waiting:$sessionId:$seqToken"
            val title = if (projectKey != null) {
                appText.get(R.string.alert_session_waiting_title_project, projectKey)
            } else {
                appText.get(R.string.alert_session_waiting_title)
            }
            AlertCandidate(
                channel = AlertChannel.SESSION_WAITING_REPLY,
                dedupKey = dedupKey,
                title = title,
                body = label,
                deepLink = AlertDeepLink.RemoteSessionWaiting(
                    sessionId = sessionId,
                    projectKey = projectKey,
                ),
                createdAtEpochMs = nowEpochMs,
                notificationId = stableNotificationId(AlertChannel.SESSION_WAITING_REPLY, dedupKey),
            )
        }
    }

    fun classifyOwnerQuestionsAndApprovals(
        previous: PortfolioSnapshot?,
        current: PortfolioSnapshot,
        nowEpochMs: Long,
        appText: AppText,
    ): List<AlertCandidate> {
        val prev = previous?.inboxSummary
        val curr = current.inboxSummary
        val approvalsDelta = curr.pendingApprovals - (prev?.pendingApprovals ?: 0)
        val questionsDelta = curr.pendingQuestions - (prev?.pendingQuestions ?: 0)
        val actionsDelta = curr.pendingOwnerActions - (prev?.pendingOwnerActions ?: 0)
        if (approvalsDelta <= 0 && questionsDelta <= 0 && actionsDelta <= 0) {
            return emptyList()
        }
        val parts = buildList {
            if (approvalsDelta > 0) add(appText.get(R.string.alert_owner_part_approvals, curr.pendingApprovals))
            if (questionsDelta > 0) add(appText.get(R.string.alert_owner_part_questions, curr.pendingQuestions))
            if (actionsDelta > 0) add(appText.get(R.string.alert_owner_part_actions, curr.pendingOwnerActions))
        }
        val tabKind = when {
            approvalsDelta > 0 -> "APPROVALS"
            questionsDelta > 0 -> "QUESTIONS"
            else -> "OWNER_ACTIONS"
        }
        val dedupKey = "owner_triage:${curr.pendingApprovals}:${curr.pendingQuestions}:${curr.pendingOwnerActions}"
        return listOf(
            AlertCandidate(
                channel = AlertChannel.OWNER_QUESTIONS_APPROVALS,
                dedupKey = dedupKey,
                title = appText.get(R.string.alert_owner_title),
                body = appText.get(R.string.alert_owner_body, parts.joinToString(", ")),
                deepLink = AlertDeepLink.OwnerTriageInbox(tabKind = tabKind),
                createdAtEpochMs = nowEpochMs,
                notificationId = stableNotificationId(AlertChannel.OWNER_QUESTIONS_APPROVALS, dedupKey),
            ),
        )
    }

    private fun parseObject(raw: String): JsonObject? {
        if (raw.isBlank()) return null
        return runCatching { json.parseToJsonElement(raw) as? JsonObject }.getOrNull()
    }

    private fun JsonObject.stringField(name: String): String? =
        (this[name] as? JsonPrimitive)?.contentOrNull

    private fun JsonObject.intField(name: String): Int? =
        (this[name] as? JsonPrimitive)?.intOrNull

    private fun JsonObject.boolField(name: String): Boolean? =
        (this[name] as? JsonPrimitive)?.booleanOrNull
}
