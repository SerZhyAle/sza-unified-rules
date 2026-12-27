package com.sza.pqcontrol.ui.shell

import androidx.annotation.StringRes
import com.sza.pqcontrol.R
import com.sza.pqcontrol.reader.MobileReportKind
import com.sza.pqcontrol.triage.InlineVoiceDictationSeam
import com.sza.pqcontrol.triage.TriageTabKind

enum class PqDestination(
    val routeKey: String,
    @StringRes val labelRes: Int,
) {
    HOME("home", R.string.nav_home),
    PROJECTS("projects", R.string.nav_projects),
    WORKERS("workers", R.string.nav_workers),
    LIMITS("limits", R.string.nav_limits),
    SETTINGS("settings", R.string.nav_settings),
}

enum class WindowWidthBucket {
    COMPACT,
    MEDIUM,
    EXPANDED,
}

enum class NavigationChrome {
    BOTTOM_BAR,
    NAVIGATION_RAIL,
}

data class AdaptiveShellLayout(
    val chrome: NavigationChrome,
    val isTwoPaneProjectsEnabled: Boolean,
)

object AdaptiveShellLayoutResolver {
    fun resolve(widthBucket: WindowWidthBucket): AdaptiveShellLayout = when (widthBucket) {
        WindowWidthBucket.COMPACT -> AdaptiveShellLayout(
            chrome = NavigationChrome.BOTTOM_BAR,
            isTwoPaneProjectsEnabled = false,
        )

        WindowWidthBucket.MEDIUM -> AdaptiveShellLayout(
            chrome = NavigationChrome.NAVIGATION_RAIL,
            isTwoPaneProjectsEnabled = false,
        )

        WindowWidthBucket.EXPANDED -> AdaptiveShellLayout(
            chrome = NavigationChrome.NAVIGATION_RAIL,
            isTwoPaneProjectsEnabled = true,
        )
    }
}

/**
 * Extension seams wired by sibling tickets without coupling the scaffold to unbuilt features.
 */
interface VoiceCaptureSeam {
    val isAvailable: Boolean
    fun openVoiceCapture(preselectedProject: String?)

    val supportsInlineDictation: Boolean
        get() = false

    fun dictateInlinePrompt(
        projectKey: String?,
        ticketId: String?,
        existingText: String,
        onTranscript: (String) -> Unit,
    ) {
        // Default no-op until CANONR-1015 wires inline STT dictation.
    }
}

interface TriageSeam {
    val isAvailable: Boolean
    fun openTriageInbox()

    fun openTriageTab(tab: TriageTabKind, ticketRef: String? = null) {
        openTriageInbox()
    }

    fun openSpecReader(projectKey: String, ticketId: String) {
        openTriageInbox()
    }

    fun openReportReader(kind: MobileReportKind = MobileReportKind.DAILY_WATCH) {
        openTriageInbox()
    }
}

interface RemoteSessionsSeam {
    val isAvailable: Boolean
    fun openProjectSessions(projectKey: String)

    fun openSessionLauncher(projectKey: String, ticketId: String? = null) {
        openProjectSessions(projectKey)
    }

    fun openLiveSessions(projectFilter: String? = null) {
        if (!projectFilter.isNullOrBlank()) {
            openProjectSessions(projectFilter)
        }
    }

    fun attachToSession(sessionId: String, projectKey: String? = null) {
        if (!projectKey.isNullOrBlank()) {
            openProjectSessions(projectKey)
        }
    }
}

interface RemoteBuildSeam {
    val isAvailable: Boolean
    fun startBuildAndDeliver(projectKey: String)
}

interface GuidedRunnerSeam {
    val isAvailable: Boolean
    fun openSkillScriptRunner(projectKey: String? = null, ticketId: String? = null)
}

interface BridgeClientSeam {
    val isPaired: Boolean
    fun openPairingFlow()
}

interface TestLabSeam {
    val isAvailable: Boolean
    fun openTestLab(targetId: String? = null)
}

data class PqExtensionSeams(
    val voiceCapture: VoiceCaptureSeam? = null,
    val triage: TriageSeam? = null,
    val remoteSessions: RemoteSessionsSeam? = null,
    val remoteBuild: RemoteBuildSeam? = null,
    val guidedRunner: GuidedRunnerSeam? = null,
    val bridgeClient: BridgeClientSeam? = null,
    val inlineVoiceDictation: InlineVoiceDictationSeam? = null,
    val testLab: TestLabSeam? = null,
)
