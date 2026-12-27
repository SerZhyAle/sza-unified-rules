package com.sza.pqcontrol.domain.lab

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import androidx.annotation.StringRes
import com.sza.pqcontrol.domain.model.AuthRejectionKind
import com.sza.pqcontrol.domain.model.ConnectionState
import com.sza.pqcontrol.domain.model.OfflineReason
import com.sza.pqcontrol.domain.sessions.HighRiskGrantStatus
import com.sza.pqcontrol.reader.ImageZoomState
import com.sza.pqcontrol.ui.shell.AdaptiveShellLayoutResolver
import com.sza.pqcontrol.ui.shell.WindowWidthBucket
import java.time.Instant
import java.time.OffsetDateTime
import java.util.Locale

const val MAX_LAB_TARGET_LENGTH = 128
const val MAX_SCREENSHOT_BYTES = 8 * 1024 * 1024
const val NO_AUTO_WAKE_ON_REFRESH = true
@StringRes
val PERSONAL_DEVICE_SAFETY_NOTICE: Int = R.string.lab_msg_personal_safety

enum class LabTargetKind(@StringRes val labelRes: Int) {
    WINDOWS_STAGE(R.string.lab_kind_windows_stage),
    ANDROID_DEVICE(R.string.lab_kind_android_device),
    EMULATOR(R.string.lab_kind_emulator),
    BROWSER_PROFILE(R.string.lab_kind_browser_profile);

    companion object {
        fun fromWire(raw: String?, targetId: String = ""): LabTargetKind {
            val normalized = raw?.trim()?.lowercase(Locale.US).orEmpty()
            return when (normalized) {
                "windows_stage", "windowsstages", "windows-stage", "stage", "vm" -> WINDOWS_STAGE
                "android_device", "androiddevices", "android-device", "phone", "watch", "tablet", "device" -> ANDROID_DEVICE
                "emulator", "emulators", "avd" -> EMULATOR
                "browser_profile", "browserprofiles", "browser-profile", "browser" -> BROWSER_PROFILE
                else -> inferFromTargetId(targetId)
            }
        }

        private fun inferFromTargetId(targetId: String): LabTargetKind {
            val lower = targetId.trim().lowercase(Locale.US)
            return when {
                lower.startsWith("stage:") || lower.contains("staging") -> WINDOWS_STAGE
                lower.startsWith("emulator-") || lower.startsWith("avd:") -> EMULATOR
                lower.startsWith("browser:") -> BROWSER_PROFILE
                else -> ANDROID_DEVICE
            }
        }
    }
}

enum class LabPowerState(
    @StringRes val labelRes: Int,
    @StringRes val summaryRes: Int,
) {
    ONLINE(
        labelRes = R.string.lab_state_online,
        summaryRes = R.string.lab_state_online_summary,
    ),
    RUNNING(
        labelRes = R.string.lab_state_running,
        summaryRes = R.string.lab_state_running_summary,
    ),
    SLEEPING(
        labelRes = R.string.lab_state_sleeping,
        summaryRes = R.string.lab_state_sleeping_summary,
    ),
    OFFLINE(
        labelRes = R.string.lab_state_offline,
        summaryRes = R.string.lab_state_offline_summary,
    ),
    UNREACHABLE(
        labelRes = R.string.lab_state_unreachable,
        summaryRes = R.string.lab_state_unreachable_summary,
    ),
    OWNER_HELD(
        labelRes = R.string.lab_state_owner_held,
        summaryRes = R.string.lab_state_owner_held_summary,
    ),
    UNKNOWN(
        labelRes = R.string.lab_state_unknown,
        summaryRes = R.string.lab_state_unknown_summary,
    );

    val isAwake: Boolean
        get() = this == ONLINE || this == RUNNING

    val isSleeping: Boolean
        get() = this == SLEEPING

    val isOfflineOrUnreachable: Boolean
        get() = this == OFFLINE || this == UNREACHABLE

    companion object {
        fun fromWire(
            stateRaw: String?,
            awakeFlag: Boolean?,
            onlineFlag: Boolean?,
            isOwnerHeld: Boolean,
        ): LabPowerState {
            val normalized = stateRaw?.trim()?.lowercase(Locale.US).orEmpty()
            val base = when (normalized) {
                "online", "ready" -> ONLINE
                "running", "awake", "active", "started" -> RUNNING
                "sleeping", "saved", "paused", "asleep", "stopped" -> SLEEPING
                "offline", "disconnected" -> OFFLINE
                "unreachable", "timeout", "error" -> UNREACHABLE
                "ownerheld", "owner-hold", "owner_held", "held" -> OWNER_HELD
                else -> when {
                    awakeFlag == true -> RUNNING
                    awakeFlag == false -> SLEEPING
                    onlineFlag == true -> ONLINE
                    onlineFlag == false -> OFFLINE
                    else -> UNKNOWN
                }
            }
            return if (base == UNKNOWN && isOwnerHeld) OWNER_HELD else base
        }
    }
}

enum class LabTargetFilter(@StringRes val labelRes: Int) {
    ALL(R.string.lab_filter_all),
    WINDOWS_STAGES(R.string.lab_filter_stages),
    DEVICES_EMULATORS(R.string.lab_filter_devices),
    LEASED_OR_HELD(R.string.lab_filter_leased),
}

enum class LabGrantTier(val displayName: String) {
    READ_ONLY("Read-Only"),
    EVERYDAY("Everyday Control"),
    HIGH_RISK("High-Risk Control"),
}

enum class LabFeedbackTone {
    INFO,
    SUCCESS,
    WARNING,
    ERROR,
}

object LabTargetValidator {
    fun validateTarget(raw: String, appText: AppText): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) {
            return appText.get(R.string.lab_msg_id_required)
        }
        if (trimmed.length > MAX_LAB_TARGET_LENGTH) {
            return appText.get(R.string.lab_msg_id_too_long, MAX_LAB_TARGET_LENGTH)
        }
        if (trimmed == "*" || trimmed.equals("all", ignoreCase = true)) {
            return appText.get(R.string.lab_msg_id_wildcard)
        }
        if (trimmed.contains("..") || trimmed.contains('/') || trimmed.contains('\\')) {
            return appText.get(R.string.lab_msg_id_path)
        }
        if (trimmed.any { it.code < 0x20 || it.code == 0x7F }) {
            return appText.get(R.string.lab_msg_id_control)
        }
        return null
    }
}

data class LabTargetLease(
    val owner: String = "",
    val sessionId: String = "",
    val projectKey: String = "",
    val ticketId: String = "",
    val reason: String = "",
    val claimedAtUtc: String = "",
    val heldDurationSeconds: Long? = null,
    val isStale: Boolean = false,
    val isOwnerHold: Boolean = false,
) {
    val hasActiveHolder: Boolean
        get() = owner.isNotBlank() || sessionId.isNotBlank() || isOwnerHold

    fun formatHeldDuration(nowEpochMs: Long, appText: AppText): String {
        val explicitSeconds = heldDurationSeconds
        val deltaSec = if (explicitSeconds != null && explicitSeconds >= 0L) {
            explicitSeconds
        } else {
            val claimedMs = parseUtcEpochMs(claimedAtUtc) ?: return ""
            ((nowEpochMs - claimedMs) / 1_000L).coerceAtLeast(0L)
        }
        return formatSeconds(deltaSec, appText)
    }

    companion object {
        fun parseUtcEpochMs(utcIso: String): Long? {
            val trimmed = utcIso.trim()
            if (trimmed.isEmpty()) return null
            return runCatching { OffsetDateTime.parse(trimmed).toInstant().toEpochMilli() }
                .getOrElse { runCatching { Instant.parse(trimmed).toEpochMilli() }.getOrNull() }
        }

        fun formatSeconds(deltaSec: Long, appText: AppText): String {
            val safe = deltaSec.coerceAtLeast(0L)
            return when {
                safe < 10L -> appText.get(R.string.lab_age_now)
                safe < 60L -> appText.get(R.string.lab_age_seconds, safe)
                safe < 3_600L -> appText.get(R.string.lab_age_minutes, safe / 60L)
                safe < 86_400L -> {
                    val hours = safe / 3_600L
                    val minutes = (safe % 3_600L) / 60L
                    appText.get(R.string.lab_age_hours, hours, minutes)
                }

                else -> {
                    val days = safe / 86_400L
                    val hours = (safe % 86_400L) / 3_600L
                    appText.get(R.string.lab_age_days, days, hours)
                }
            }
        }
    }
}

data class LabResourceUsage(
    val poolName: String,
    val displayName: String,
    val used: Int,
    val capacity: Int,
    val staleCount: Int = 0,
) {
    val isAtCapacity: Boolean
        get() = capacity > 0 && used >= capacity

    val badgeText: String
        get() = if (capacity > 0) "$displayName: $used/$capacity" else "$displayName: $used"
}

data class LabTargetItem(
    val targetId: String,
    val displayName: String,
    val kind: LabTargetKind,
    val state: LabPowerState,
    val isOwnerHeld: Boolean = false,
    val ownerHoldNote: String = "",
    val lease: LabTargetLease? = null,
    val supportsWakeSleep: Boolean = (kind == LabTargetKind.WINDOWS_STAGE),
    val supportsScreenshot: Boolean = (kind != LabTargetKind.BROWSER_PROFILE),
    val isPersonalDevice: Boolean = (kind == LabTargetKind.ANDROID_DEVICE),
    val resolution: String = "",
    val displayScale: String = "",
    val freeDiskText: String = "",
    val deviceModel: String = "",
    val osVersion: String = "",
    val batteryPercent: Int? = null,
    val diagnostic: String = "",
    val resourceTags: List<String> = emptyList(),
) {
    val canWake: Boolean
        get() = supportsWakeSleep && (state.isSleeping || state == LabPowerState.OFFLINE || state == LabPowerState.UNKNOWN)

    val canSleep: Boolean
        get() = supportsWakeSleep && (state.isAwake || (state == LabPowerState.OWNER_HELD && kind == LabTargetKind.WINDOWS_STAGE))

    val canCaptureScreenshot: Boolean
        get() = supportsScreenshot && state.isAwake

    fun effectiveStateLabel(appText: AppText): String =
        if (isOwnerHeld && state.isAwake) {
            appText.get(R.string.lab_state_with_hold, appText.get(state.labelRes))
        } else if (isOwnerHeld) {
            appText.get(LabPowerState.OWNER_HELD.labelRes)
        } else {
            appText.get(state.labelRes)
        }

    fun effectivePlainLanguageState(appText: AppText): String =
        when {
            diagnostic.isNotBlank() && state.isOfflineOrUnreachable -> diagnostic
            isOwnerHeld && ownerHoldNote.isNotBlank() -> appText.get(R.string.lab_msg_held_note, ownerHoldNote)
            isOwnerHeld && state.isSleeping ->
                appText.get(R.string.lab_msg_held_sleeping)
            isOwnerHeld -> appText.get(LabPowerState.OWNER_HELD.summaryRes)
            diagnostic.isNotBlank() -> diagnostic
            else -> appText.get(state.summaryRes)
        }
}

data class LabSnapshot(
    val capturedAtUtc: String = "",
    val targets: List<LabTargetItem> = emptyList(),
    val resourceUsage: List<LabResourceUsage> = emptyList(),
)

data class LabGrantRefusalInfo(
    val verb: String,
    val reason: String,
    val requiredTier: LabGrantTier,
    val httpEquivalentCode: Int = 403,
    val userGuidance: String,
    val canSelfWiden: Boolean = false,
    val guidanceSteps: List<String>,
)

data class LabOpFeedback(
    val message: String,
    val tone: LabFeedbackTone,
)

data class LabHoldAck(
    val targetId: String,
    val isOwnerHeld: Boolean,
    val note: String,
    val message: String,
)

data class StagePowerAck(
    val stageName: String,
    val isWake: Boolean,
    val resultingState: LabPowerState,
    val message: String,
    val reclaimedMemoryMb: Int? = null,
    val skippedOwnerHold: Boolean = false,
    val viewerAttached: Boolean = false,
)

data class StageScreenshotCapture(
    val targetId: String,
    val targetName: String,
    val imageBytes: ByteArray,
    val mimeType: String,
    val width: Int,
    val height: Int,
    val capturedAtUtc: String,
    val sizeBytes: Int = imageBytes.size,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is StageScreenshotCapture) return false
        return targetId == other.targetId &&
            targetName == other.targetName &&
            imageBytes.contentEquals(other.imageBytes) &&
            mimeType == other.mimeType &&
            width == other.width &&
            height == other.height &&
            capturedAtUtc == other.capturedAtUtc &&
            sizeBytes == other.sizeBytes
    }

    override fun hashCode(): Int {
        var result = targetId.hashCode()
        result = 31 * result + targetName.hashCode()
        result = 31 * result + imageBytes.contentHashCode()
        result = 31 * result + mimeType.hashCode()
        result = 31 * result + width
        result = 31 * result + height
        result = 31 * result + capturedAtUtc.hashCode()
        result = 31 * result + sizeBytes
        return result
    }
}

sealed interface StageScreenshotViewerState {
    data object Hidden : StageScreenshotViewerState

    data class Loading(
        val targetId: String,
        val targetName: String,
    ) : StageScreenshotViewerState

    data class Ready(
        val capture: StageScreenshotCapture,
        val zoom: ImageZoomState = ImageZoomState(),
        val isRefreshing: Boolean = false,
    ) : StageScreenshotViewerState

    data class Error(
        val targetId: String,
        val targetName: String,
        val message: String,
        val canRetry: Boolean,
        val isSleepingStage: Boolean = false,
        val isOffline: Boolean = false,
    ) : StageScreenshotViewerState
}

sealed interface LabAccessGate {
    data object Ready : LabAccessGate

    data class Offline(
        val reason: String,
        val cachedTargetsPreserved: Boolean = true,
    ) : LabAccessGate

    data class AuthRejected(
        val reason: String,
    ) : LabAccessGate

    data class MissingHighRiskGrant(
        val refusal: LabGrantRefusalInfo,
    ) : LabAccessGate

    data class MissingEverydayGrant(
        val refusal: LabGrantRefusalInfo,
    ) : LabAccessGate
}

object LabAccessGateResolver {
    fun highRiskPcGuidanceSteps(appText: AppText): List<String> = listOf(
        appText.get(R.string.lab_guide_step1),
        appText.get(R.string.lab_guide_step2),
        appText.get(R.string.lab_guide_step3),
        appText.get(R.string.lab_guide_step4_high_risk),
    )

    fun everydayPcGuidanceSteps(appText: AppText): List<String> = listOf(
        appText.get(R.string.lab_guide_step1),
        appText.get(R.string.lab_guide_step2),
        appText.get(R.string.lab_guide_step3),
        appText.get(R.string.lab_guide_step4_everyday),
    )

    fun resolve(
        connectionState: ConnectionState,
        highRiskGrantStatus: HighRiskGrantStatus,
        everydayGrantStatus: HighRiskGrantStatus,
        lastGrantRefusal: LabGrantRefusalInfo?,
        appText: AppText,
    ): LabAccessGate = when (connectionState) {
        is ConnectionState.Offline -> LabAccessGate.Offline(
            reason = connectionState.detail?.takeIf { it.isNotBlank() }
                ?: appText.get(R.string.lab_msg_gate_offline),
            cachedTargetsPreserved = true,
        )

        is ConnectionState.Connecting -> LabAccessGate.Offline(
            reason = appText.get(R.string.lab_msg_gate_connecting),
            cachedTargetsPreserved = true,
        )

        ConnectionState.Unpaired -> LabAccessGate.Offline(
            reason = appText.get(R.string.lab_msg_gate_unpaired),
            cachedTargetsPreserved = true,
        )

        is ConnectionState.AuthRejected -> LabAccessGate.AuthRejected(
            reason = connectionState.reason.ifBlank {
                appText.get(R.string.lab_msg_gate_auth)
            },
        )

        is ConnectionState.Connected -> {
            when {
                everydayGrantStatus == HighRiskGrantStatus.MISSING_GRANT -> {
                    val refusal = lastGrantRefusal?.takeIf { it.requiredTier == LabGrantTier.EVERYDAY }
                        ?: defaultRefusal(
                            verb = "lab hold",
                            requiredTier = LabGrantTier.EVERYDAY,
                            guidanceSteps = everydayPcGuidanceSteps(appText),
                            appText = appText,
                        )
                    LabAccessGate.MissingEverydayGrant(refusal.copy(canSelfWiden = false))
                }

                highRiskGrantStatus == HighRiskGrantStatus.MISSING_GRANT -> {
                    val refusal = lastGrantRefusal?.takeIf { it.requiredTier == LabGrantTier.HIGH_RISK }
                        ?: defaultRefusal(
                            verb = "stage wake",
                            requiredTier = LabGrantTier.HIGH_RISK,
                            guidanceSteps = highRiskPcGuidanceSteps(appText),
                            appText = appText,
                        )
                    LabAccessGate.MissingHighRiskGrant(refusal.copy(canSelfWiden = false))
                }

                else -> LabAccessGate.Ready
            }
        }
    }

    fun defaultRefusal(
        verb: String,
        requiredTier: LabGrantTier,
        appText: AppText,
        reason: String = "",
        guidanceSteps: List<String> = when (requiredTier) {
            LabGrantTier.HIGH_RISK -> highRiskPcGuidanceSteps(appText)
            LabGrantTier.EVERYDAY -> everydayPcGuidanceSteps(appText)
            LabGrantTier.READ_ONLY -> highRiskPcGuidanceSteps(appText)
        },
    ): LabGrantRefusalInfo {
        val defaultReason = reason.ifBlank {
            if (requiredTier == LabGrantTier.HIGH_RISK) "high-risk-grant-required" else "everyday-grant-required"
        }
        return LabGrantRefusalInfo(
            verb = verb,
            reason = defaultReason,
            requiredTier = requiredTier,
            httpEquivalentCode = 403,
            userGuidance = appText.get(R.string.lab_msg_refusal_guidance, requiredTier.displayName),
            canSelfWiden = false,
            guidanceSteps = guidanceSteps,
        )
    }
}

enum class LabPaneMode {
    TWO_PANE,
    STACKED_LIST,
}

object AdaptiveLabLayoutResolver {
    fun resolve(widthBucket: WindowWidthBucket): LabPaneMode {
        val shellLayout = AdaptiveShellLayoutResolver.resolve(widthBucket)
        return if (shellLayout.isTwoPaneProjectsEnabled) {
            LabPaneMode.TWO_PANE
        } else {
            LabPaneMode.STACKED_LIST
        }
    }
}

data class TestLabSummaryCounts(
    val totalTargets: Int = 0,
    val awakeStages: Int = 0,
    val sleepingStages: Int = 0,
    val leasedCount: Int = 0,
    val ownerHeldCount: Int = 0,
)

object TestLabProjector {
    private fun groupRank(kind: LabTargetKind): Int = when (kind) {
        LabTargetKind.WINDOWS_STAGE -> 0
        LabTargetKind.ANDROID_DEVICE -> 1
        LabTargetKind.EMULATOR -> 2
        LabTargetKind.BROWSER_PROFILE -> 3
    }

    fun summarize(targets: List<LabTargetItem>): TestLabSummaryCounts = TestLabSummaryCounts(
        totalTargets = targets.size,
        awakeStages = targets.count { it.kind == LabTargetKind.WINDOWS_STAGE && it.state.isAwake },
        sleepingStages = targets.count { it.kind == LabTargetKind.WINDOWS_STAGE && it.state.isSleeping },
        leasedCount = targets.count { it.lease?.hasActiveHolder == true },
        ownerHeldCount = targets.count { it.isOwnerHeld },
    )

    fun project(
        targets: List<LabTargetItem>,
        filter: LabTargetFilter,
        searchQuery: String,
        appText: AppText,
    ): List<LabTargetItem> {
        val normSearch = searchQuery.trim().lowercase(Locale.US)
        return targets
            .filter { target ->
                when (filter) {
                    LabTargetFilter.ALL -> true
                    LabTargetFilter.WINDOWS_STAGES -> target.kind == LabTargetKind.WINDOWS_STAGE
                    LabTargetFilter.DEVICES_EMULATORS ->
                        target.kind == LabTargetKind.ANDROID_DEVICE || target.kind == LabTargetKind.EMULATOR
                    LabTargetFilter.LEASED_OR_HELD ->
                        target.isOwnerHeld || target.lease?.hasActiveHolder == true
                }
            }
            .filter { target ->
                if (normSearch.isEmpty()) {
                    true
                } else {
                    target.displayName.lowercase(Locale.US).contains(normSearch) ||
                        target.targetId.lowercase(Locale.US).contains(normSearch) ||
                        appText.get(target.kind.labelRes).lowercase(Locale.US).contains(normSearch) ||
                        target.effectiveStateLabel(appText).lowercase(Locale.US).contains(normSearch) ||
                        target.ownerHoldNote.lowercase(Locale.US).contains(normSearch) ||
                        target.lease?.owner.orEmpty().lowercase(Locale.US).contains(normSearch) ||
                        target.lease?.ticketId.orEmpty().lowercase(Locale.US).contains(normSearch) ||
                        target.lease?.reason.orEmpty().lowercase(Locale.US).contains(normSearch) ||
                        target.lease?.projectKey.orEmpty().lowercase(Locale.US).contains(normSearch)
                }
            }
            .sortedWith(
                compareBy<LabTargetItem> { groupRank(it.kind) }
                    .thenByDescending { it.isOwnerHeld || it.lease?.hasActiveHolder == true }
                    .thenBy { it.displayName.lowercase(Locale.US) }
                    .thenBy { it.targetId.lowercase(Locale.US) },
            )
    }
}

data class TestLabPanelState(
    val isOpen: Boolean = false,
    val isRefreshing: Boolean = false,
    val snapshot: LabSnapshot = LabSnapshot(),
    val filter: LabTargetFilter = LabTargetFilter.ALL,
    val searchQuery: String = "",
    val selectedTargetId: String? = null,
    val busyTargetIds: Set<String> = emptySet(),
    val highRiskGrantStatus: HighRiskGrantStatus = HighRiskGrantStatus.UNKNOWN,
    val everydayGrantStatus: HighRiskGrantStatus = HighRiskGrantStatus.UNKNOWN,
    val lastGrantRefusal: LabGrantRefusalInfo? = null,
    val feedback: LabOpFeedback? = null,
    val screenshotViewer: StageScreenshotViewerState = StageScreenshotViewerState.Hidden,
    val lastError: String? = null,
)

sealed interface TestLabOpResult<out T> {
    data class Success<out T>(
        val data: T,
        val requestId: String = "",
    ) : TestLabOpResult<T>

    data class GrantRequired(
        val refusal: LabGrantRefusalInfo,
    ) : TestLabOpResult<Nothing>

    data class AuthRejected(
        val kind: AuthRejectionKind,
        val reason: String,
        val httpEquivalentCode: Int = 401,
    ) : TestLabOpResult<Nothing>

    data class Offline(
        val reason: OfflineReason,
        val detail: String? = null,
    ) : TestLabOpResult<Nothing>

    data class InvalidInput(
        val reason: String,
    ) : TestLabOpResult<Nothing>

    data class Failed(
        val outcome: String,
        val exitCode: Int,
        val reason: String,
    ) : TestLabOpResult<Nothing>
}
