package com.sza.pqcontrol.domain.notifications

object AlertIntentContract {
    const val ACTION_OPEN_ALERT = "com.sza.pqcontrol.action.OPEN_ALERT"

    const val EXTRA_ROUTE = "pq_alert_route"
    const val EXTRA_CHANNEL = "pq_alert_channel"
    const val EXTRA_PROJECT_KEY = "pq_alert_project_key"
    const val EXTRA_SLOT_ID = "pq_alert_slot_id"
    const val EXTRA_PROVIDER = "pq_alert_provider"
    const val EXTRA_POOL = "pq_alert_pool"
    const val EXTRA_DEDUP_KEY = "pq_alert_dedup_key"
    const val EXTRA_BUILD_ID = "pq_alert_build_id"
    const val EXTRA_SESSION_ID = "pq_alert_session_id"
    const val EXTRA_TAB_KIND = "pq_alert_tab_kind"
    const val EXTRA_TICKET_REF = "pq_alert_ticket_ref"

    const val ROUTE_NIGHTLY_HEALTH = "nightly_health"
    const val ROUTE_LIVE_WORKERS = "live_workers"
    const val ROUTE_PROVIDER_LIMITS = "provider_limits"
    const val ROUTE_STORE_CRASH = "store_crash"
    const val ROUTE_INSTALL_BUILD = "install_build"
    const val ROUTE_SESSION_WAITING = "session_waiting"
    const val ROUTE_OWNER_TRIAGE = "owner_triage"

    fun toExtrasMap(channel: AlertChannel, deepLink: AlertDeepLink): Map<String, String> = buildMap {
        put(EXTRA_CHANNEL, channel.channelId)
        when (deepLink) {
            is AlertDeepLink.NightlyHealth -> {
                put(EXTRA_ROUTE, ROUTE_NIGHTLY_HEALTH)
                put(EXTRA_PROJECT_KEY, deepLink.projectKey)
            }

            is AlertDeepLink.LiveWorkers -> {
                put(EXTRA_ROUTE, ROUTE_LIVE_WORKERS)
                deepLink.slotId?.takeIf { it.isNotBlank() }?.let { put(EXTRA_SLOT_ID, it) }
                deepLink.projectKey?.takeIf { it.isNotBlank() }?.let { put(EXTRA_PROJECT_KEY, it) }
            }

            is AlertDeepLink.ProviderLimits -> {
                put(EXTRA_ROUTE, ROUTE_PROVIDER_LIMITS)
                deepLink.provider?.takeIf { it.isNotBlank() }?.let { put(EXTRA_PROVIDER, it) }
                deepLink.pool?.takeIf { it.isNotBlank() }?.let { put(EXTRA_POOL, it) }
            }

            is AlertDeepLink.StoreCrashReport -> {
                put(EXTRA_ROUTE, ROUTE_STORE_CRASH)
                deepLink.projectKey?.takeIf { it.isNotBlank() }?.let { put(EXTRA_PROJECT_KEY, it) }
                deepLink.dedupKey?.takeIf { it.isNotBlank() }?.let { put(EXTRA_DEDUP_KEY, it) }
            }

            is AlertDeepLink.InstallBuildSheet -> {
                put(EXTRA_ROUTE, ROUTE_INSTALL_BUILD)
                put(EXTRA_PROJECT_KEY, deepLink.projectKey)
                deepLink.buildId?.takeIf { it.isNotBlank() }?.let { put(EXTRA_BUILD_ID, it) }
            }

            is AlertDeepLink.RemoteSessionWaiting -> {
                put(EXTRA_ROUTE, ROUTE_SESSION_WAITING)
                put(EXTRA_SESSION_ID, deepLink.sessionId)
                deepLink.projectKey?.takeIf { it.isNotBlank() }?.let { put(EXTRA_PROJECT_KEY, it) }
            }

            is AlertDeepLink.OwnerTriageInbox -> {
                put(EXTRA_ROUTE, ROUTE_OWNER_TRIAGE)
                deepLink.tabKind?.takeIf { it.isNotBlank() }?.let { put(EXTRA_TAB_KIND, it) }
                deepLink.ticketRef?.takeIf { it.isNotBlank() }?.let { put(EXTRA_TICKET_REF, it) }
            }
        }
    }

    fun parseDeepLink(extras: Map<String, String?>): AlertDeepLink? {
        val route = extras[EXTRA_ROUTE]?.trim()?.lowercase() ?: return null
        return when (route) {
            ROUTE_NIGHTLY_HEALTH -> {
                val projectKey = extras[EXTRA_PROJECT_KEY]?.trim().orEmpty()
                if (projectKey.isEmpty()) null else AlertDeepLink.NightlyHealth(projectKey)
            }

            ROUTE_LIVE_WORKERS -> AlertDeepLink.LiveWorkers(
                slotId = extras[EXTRA_SLOT_ID]?.trim()?.takeIf { it.isNotEmpty() },
                projectKey = extras[EXTRA_PROJECT_KEY]?.trim()?.takeIf { it.isNotEmpty() },
            )

            ROUTE_PROVIDER_LIMITS -> AlertDeepLink.ProviderLimits(
                provider = extras[EXTRA_PROVIDER]?.trim()?.takeIf { it.isNotEmpty() },
                pool = extras[EXTRA_POOL]?.trim()?.takeIf { it.isNotEmpty() },
            )

            ROUTE_STORE_CRASH -> AlertDeepLink.StoreCrashReport(
                projectKey = extras[EXTRA_PROJECT_KEY]?.trim()?.takeIf { it.isNotEmpty() },
                dedupKey = extras[EXTRA_DEDUP_KEY]?.trim()?.takeIf { it.isNotEmpty() },
            )

            ROUTE_INSTALL_BUILD -> {
                val projectKey = extras[EXTRA_PROJECT_KEY]?.trim().orEmpty()
                if (projectKey.isEmpty()) {
                    null
                } else {
                    AlertDeepLink.InstallBuildSheet(
                        projectKey = projectKey,
                        buildId = extras[EXTRA_BUILD_ID]?.trim()?.takeIf { it.isNotEmpty() },
                    )
                }
            }

            ROUTE_SESSION_WAITING -> {
                val sessionId = extras[EXTRA_SESSION_ID]?.trim().orEmpty()
                if (sessionId.isEmpty()) {
                    null
                } else {
                    AlertDeepLink.RemoteSessionWaiting(
                        sessionId = sessionId,
                        projectKey = extras[EXTRA_PROJECT_KEY]?.trim()?.takeIf { it.isNotEmpty() },
                    )
                }
            }

            ROUTE_OWNER_TRIAGE -> AlertDeepLink.OwnerTriageInbox(
                tabKind = extras[EXTRA_TAB_KIND]?.trim()?.takeIf { it.isNotEmpty() },
                ticketRef = extras[EXTRA_TICKET_REF]?.trim()?.takeIf { it.isNotEmpty() },
            )

            else -> null
        }
    }
}

/**
 * Deterministic positive notification ID derived from channel and deduplication key.
 */
fun stableNotificationId(channel: AlertChannel, dedupKey: String): Int {
    val seed = "${channel.channelId}|$dedupKey"
    var hash = 2166136261L.toInt()
    for (ch in seed) {
        hash = hash xor ch.code
        hash *= 16777619
    }
    return (hash and 0x7FFF_FFFF).let { if (it == 0) channel.ordinal + 1 else it }
}
