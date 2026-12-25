package com.sza.pqcontrol.domain.voice

import com.sza.pqcontrol.domain.model.ProjectSummary
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

data class VoiceProjectRegistryEntry(
    val key: String,
    val name: String,
    val folder: String = name,
    val slug: String = "",
    val aliases: List<String> = emptyList(),
    val enabled: Boolean = true,
    val isCanonHome: Boolean = false,
)

data class VoiceRepoMatch(
    val projectKey: String,
    val hintKind: String,
    val hintText: String,
)

/**
 * Deterministic routing suggestion for one spoken task.
 * A voice task is always draftOnly = true: spoken release or publish words are flagged,
 * never executed automatically (Invariant 4).
 */
data class VoiceRoutingHint(
    val suggestedProjectKey: String? = null,
    val matchedHintKind: String? = null,
    val matchedHintText: String? = null,
    val ambiguousCandidates: List<String> = emptyList(),
    val isExplicitOverride: Boolean = false,
    val suggestedTaskType: VoiceTaskType = VoiceTaskType.FEATURE,
    val suggestPin: Boolean = false,
    val hasReleaseOrPublishPhrase: Boolean = false,
    val releasePhrases: List<String> = emptyList(),
    val draftOnly: Boolean = true,
) {
    val isAmbiguous: Boolean
        get() = ambiguousCandidates.size > 1

    val hasProjectSuggestion: Boolean
        get() = !suggestedProjectKey.isNullOrBlank()
}

/**
 * Pure Kotlin parity port of desktop VoiceRoutingHintAnalyzer.vb:
 * - matches slug -> folder -> key -> aliases with [ \t_\-]+ folding and whole-word boundaries
 * - excludes disabled, canon-home, and "canon" from auto-routing guesses
 * - detects RU/UK/EN bug, hotfix, pin, and release/publish guard phrases
 * - never executes destructive releases from voice (draftOnly is always true)
 */
object VoiceRoutingHintAnalyzer {
    const val KIND_SLUG = "slug"
    const val KIND_FOLDER = "folder"
    const val KIND_KEY = "key"
    const val KIND_ALIAS = "alias"
    const val KIND_OVERRIDE = "override"

    private const val NAME_SEPARATOR = "[ \\t_\\-]+"
    private const val NAME_BEFORE = "(?<![\\p{L}\\p{Nd}])(?<![\\p{L}\\p{Nd}][_\\-])"
    private const val NAME_AFTER = "(?![\\p{L}\\p{Nd}])(?![_\\-][\\p{L}\\p{Nd}])"

    private val bugRegex = Regex(
        "(?<![\\p{L}\\p{Nd}])(?:(?:баг|ошибк|сломал|сломан|краш|помилк|зламал|зламан)[\\p{L}\\p{Nd}]*|(?:bugs?|crash(?:es|ed|ing)?|broken|fix(?:es|ed|ing)?)(?![\\p{L}\\p{Nd}]))",
        setOf(RegexOption.IGNORE_CASE),
    )
    private val hotfixRegex = Regex(
        "(?<![\\p{L}\\p{Nd}])(?:(?:срочн|критич|блокер|хотфикс|терміно)[\\p{L}\\p{Nd}]*|(?:urgent(?:ly)?|blockers?|hotfix(?:es)?)(?![\\p{L}\\p{Nd}]))",
        setOf(RegexOption.IGNORE_CASE),
    )
    private val pinRegex = Regex(
        "(?<![\\p{L}\\p{Nd}])(?:(?:приоритет|пріоритет|вверх|вгору|наверх|закреп|срочн|терміно|блокер|хотфикс)[\\p{L}\\p{Nd}]*|(?:urgent(?:ly)?|blockers?|hotfix(?:es)?|pin(?:ned)?|priority)(?![\\p{L}\\p{Nd}]))",
        setOf(RegexOption.IGNORE_CASE),
    )
    private val releaseRegex = Regex(
        "(?<![\\p{L}\\p{Nd}])(?:(?:релиз|релізу|опублик|публикац|опубліку|публікац|выпуст|випуст|выложи|залей|залий|задеплой)[\\p{L}\\p{Nd}]*|тег(?:ом|ов|и|а|у)?(?![\\p{L}\\p{Nd}])|(?:releas(?:e|es|ed|ing)|publish(?:es|ed|ing)?|tag(?:s|ged|ging)?|upload(?:s|ed|ing)?|ship(?:s|ped|ping)?|deploy(?:s|ed|ing|ment)?)(?![\\p{L}\\p{Nd}]))",
        setOf(RegexOption.IGNORE_CASE),
    )

    private val tolerantJson = Json { ignoreUnknownKeys = true }

    fun isRoutable(entry: VoiceProjectRegistryEntry): Boolean {
        if (!entry.enabled || entry.isCanonHome) return false
        val cleanKey = entry.key.trim()
        if (cleanKey.isEmpty()) return false
        return !cleanKey.equals("canon", ignoreCase = true)
    }

    fun containsWholeName(name: String, text: String): Boolean {
        if (name.isBlank() || text.isEmpty()) return false
        val parts = name.trim()
            .split(Regex("[\\s_\\-]+"))
            .filter { it.isNotEmpty() }
            .map { Regex.escape(it) }
        if (parts.isEmpty()) return false
        val body = parts.joinToString(NAME_SEPARATOR)
        val regex = Regex("$NAME_BEFORE$body$NAME_AFTER", setOf(RegexOption.IGNORE_CASE))
        return regex.containsMatchIn(text)
    }

    fun matchRepo(entry: VoiceProjectRegistryEntry, transcript: String): VoiceRepoMatch? {
        if (!isRoutable(entry) || transcript.isBlank()) return null
        if (entry.slug.isNotBlank() && containsWholeName(entry.slug, transcript)) {
            return VoiceRepoMatch(entry.key.trim(), KIND_SLUG, entry.slug.trim())
        }
        if (entry.folder.isNotBlank() && containsWholeName(entry.folder, transcript)) {
            return VoiceRepoMatch(entry.key.trim(), KIND_FOLDER, entry.folder.trim())
        }
        if (containsWholeName(entry.key, transcript)) {
            return VoiceRepoMatch(entry.key.trim(), KIND_KEY, entry.key.trim())
        }
        for (alias in entry.aliases) {
            val clean = alias.trim()
            if (clean.isNotEmpty() && containsWholeName(clean, transcript)) {
                return VoiceRepoMatch(entry.key.trim(), KIND_ALIAS, clean)
            }
        }
        return null
    }

    fun analyze(
        transcript: String,
        registry: List<VoiceProjectRegistryEntry>,
        explicitProjectKey: String? = null,
    ): VoiceRoutingHint {
        val text = transcript
        val cleanOverride = explicitProjectKey?.trim().orEmpty()
        val chosenOverride = if (cleanOverride.isNotEmpty()) {
            registry.firstOrNull { it.enabled && it.key.trim().equals(cleanOverride, ignoreCase = true) }
        } else {
            null
        }

        val suggestedProjectKey: String?
        val matchedKind: String?
        val matchedText: String?
        val ambiguousCandidates: List<String>
        val isExplicitOverride: Boolean

        if (chosenOverride != null) {
            suggestedProjectKey = chosenOverride.key.trim()
            matchedKind = KIND_OVERRIDE
            matchedText = chosenOverride.key.trim()
            ambiguousCandidates = emptyList()
            isExplicitOverride = true
        } else {
            val matches = registry.mapNotNull { matchRepo(it, text) }
            when {
                matches.size == 1 -> {
                    val m = matches.single()
                    suggestedProjectKey = m.projectKey
                    matchedKind = m.hintKind
                    matchedText = m.hintText
                    ambiguousCandidates = emptyList()
                }
                matches.size > 1 -> {
                    suggestedProjectKey = null
                    matchedKind = null
                    matchedText = null
                    ambiguousCandidates = matches.map { it.projectKey }.distinct()
                }
                else -> {
                    suggestedProjectKey = null
                    matchedKind = null
                    matchedText = null
                    ambiguousCandidates = emptyList()
                }
            }
            isExplicitOverride = false
        }

        val isHotfix = hotfixRegex.containsMatchIn(text)
        val isBug = bugRegex.containsMatchIn(text)
        val taskType = when {
            isHotfix -> VoiceTaskType.HOTFIX
            isBug -> VoiceTaskType.BUG
            else -> VoiceTaskType.FEATURE
        }
        val suggestPin = isHotfix || pinRegex.containsMatchIn(text)

        val releasePhrases = mutableListOf<String>()
        for (match in releaseRegex.findAll(text)) {
            val phrase = match.value.trim()
            if (phrase.isNotEmpty() && releasePhrases.none { it.equals(phrase, ignoreCase = true) }) {
                releasePhrases.add(phrase)
            }
        }

        return VoiceRoutingHint(
            suggestedProjectKey = suggestedProjectKey,
            matchedHintKind = matchedKind,
            matchedHintText = matchedText,
            ambiguousCandidates = ambiguousCandidates,
            isExplicitOverride = isExplicitOverride,
            suggestedTaskType = taskType,
            suggestPin = suggestPin,
            hasReleaseOrPublishPhrase = releasePhrases.isNotEmpty(),
            releasePhrases = releasePhrases,
            draftOnly = true,
        )
    }

    /**
     * Parses INBOX-PACKET.md section 3 projects.json (and optional repos.json fields such as
     * folder, slug, aliases, enabled, role). Never throws on malformed JSON.
     */
    fun parseProjectsJson(rawJson: String): List<VoiceProjectRegistryEntry> {
        if (rawJson.isBlank()) return emptyList()
        return runCatching {
            val root = tolerantJson.parseToJsonElement(rawJson).jsonObject
            val arr = (root["projects"] ?: root["repos"]) as? JsonArray ?: return@runCatching emptyList()
            arr.mapNotNull { elem ->
                val obj = elem as? JsonObject ?: return@mapNotNull null
                val key = obj.stringOrEmpty("key").trim()
                if (key.isEmpty()) return@mapNotNull null
                val name = obj.stringOrEmpty("name").ifBlank { key }
                val pathValue = obj.stringOrEmpty("path")
                val folderFromPath = pathValue.trimEnd('/', '\\')
                    .substringAfterLast('/')
                    .substringAfterLast('\\')
                val folder = obj.stringOrEmpty("folder")
                    .ifBlank { folderFromPath }
                    .ifBlank { name }
                val slug = obj.stringOrEmpty("slug")
                val aliases = (obj["aliases"] as? JsonArray)
                    ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull?.trim()?.takeIf(String::isNotEmpty) }
                    .orEmpty()
                val enabled = (obj["enabled"] as? JsonPrimitive)?.booleanOrNull ?: true
                val role = obj.stringOrEmpty("role")
                val isCanonHome = role.equals("canon-home", ignoreCase = true)
                VoiceProjectRegistryEntry(
                    key = key,
                    name = name,
                    folder = folder,
                    slug = slug,
                    aliases = aliases,
                    enabled = enabled,
                    isCanonHome = isCanonHome,
                )
            }
        }.getOrElse { emptyList() }
    }

    fun fromPortfolioProjects(projects: List<ProjectSummary>): List<VoiceProjectRegistryEntry> =
        projects.map { project ->
            VoiceProjectRegistryEntry(
                key = project.key,
                name = project.name,
                folder = project.name,
                enabled = true,
                isCanonHome = project.key.equals("canon", ignoreCase = true),
            )
        }

    fun mergeRegistries(
        projectsJsonEntries: List<VoiceProjectRegistryEntry>,
        bridgeEntries: List<VoiceProjectRegistryEntry>,
    ): List<VoiceProjectRegistryEntry> {
        val merged = linkedMapOf<String, VoiceProjectRegistryEntry>()
        for (entry in projectsJsonEntries) {
            merged[entry.key.lowercase()] = entry
        }
        for (entry in bridgeEntries) {
            val existing = merged[entry.key.lowercase()]
            if (existing == null) {
                merged[entry.key.lowercase()] = entry
            } else {
                merged[entry.key.lowercase()] = existing.copy(
                    name = entry.name.ifBlank { existing.name },
                    folder = existing.folder.ifBlank { entry.folder },
                    slug = existing.slug.ifBlank { entry.slug },
                    aliases = (existing.aliases + entry.aliases).distinct(),
                    enabled = existing.enabled && entry.enabled,
                    isCanonHome = existing.isCanonHome || entry.isCanonHome,
                )
            }
        }
        return merged.values.toList()
    }

    private fun JsonObject.stringOrEmpty(name: String): String =
        (this[name] as? JsonPrimitive)?.contentOrNull?.trim().orEmpty()
}
