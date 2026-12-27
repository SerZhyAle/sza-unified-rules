package com.sza.pqcontrol.data.lab

import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.bridge.Base64Codec
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.lab.LabHoldAck
import com.sza.pqcontrol.domain.lab.LabPowerState
import com.sza.pqcontrol.domain.lab.LabResourceUsage
import com.sza.pqcontrol.domain.lab.LabSnapshot
import com.sza.pqcontrol.domain.lab.LabTargetItem
import com.sza.pqcontrol.domain.lab.LabTargetKind
import com.sza.pqcontrol.domain.lab.LabTargetLease
import com.sza.pqcontrol.domain.lab.MAX_SCREENSHOT_BYTES
import com.sza.pqcontrol.domain.lab.StagePowerAck
import com.sza.pqcontrol.domain.lab.StageScreenshotCapture
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import java.util.Locale
import kotlin.math.roundToLong

sealed interface ScreenshotParseResult {
    data class Ok(val capture: StageScreenshotCapture) : ScreenshotParseResult
    data class Failure(
        val message: String,
        val isSecureWindow: Boolean = false,
        val canRetry: Boolean = true,
    ) : ScreenshotParseResult
}

/**
 * Tolerant JSON parser supporting both rich LabModels.cs payloads and compact RemoteBridge hook payloads.
 * Decodes Base64 via Base64Codec for minSdk 24 NewApi compliance.
 */
object TestLabWireParser {
    private val allowedMimeTypes = setOf("image/png", "image/jpeg", "image/webp")

    fun parseLabList(rawJson: String, appText: AppText): LabSnapshot? {
        val root = runCatching {
            AtomicJsonFileSupport.json.parseToJsonElement(rawJson)
        }.getOrNull() as? JsonObject ?: return null

        val capturedAt = root.firstString("capturedAtUtc", "capturedAt")
        val targetsArray = root.firstArray("targets", "items")
        val targets = targetsArray.mapNotNull { element ->
            (element as? JsonObject)?.let(::parseTarget)
        }

        val explicitPools = parseResourcePools(root.firstArray("resourceTokens", "pools", "tokens"), appText)
        val resolvedPools = if (explicitPools.isNotEmpty()) {
            explicitPools
        } else {
            synthesizeResourcePools(targets, appText)
        }

        return LabSnapshot(
            capturedAtUtc = capturedAt,
            targets = targets,
            resourceUsage = resolvedPools,
        )
    }

    fun parseLabHoldAck(
        rawJson: String?,
        fallbackTarget: String,
        fallbackHoldOn: Boolean,
        fallbackNote: String,
        appText: AppText,
    ): LabHoldAck {
        val obj = rawJson?.takeIf { it.isNotBlank() }?.let { raw ->
            runCatching { AtomicJsonFileSupport.json.parseToJsonElement(raw) }.getOrNull() as? JsonObject
        }
        val targetId = obj?.firstString("target", "key", "id")?.ifBlank { fallbackTarget } ?: fallbackTarget
        val held = obj?.firstBoolean("ownerHold", "isOwnerHold", "isOwnerHoldActive") ?: fallbackHoldOn
        val note = obj?.firstString("note", "reason")?.ifBlank { fallbackNote } ?: fallbackNote
        val defaultMessage = if (held) {
            appText.get(R.string.lab_msg_hold_on, targetId)
        } else {
            appText.get(R.string.lab_msg_hold_off, targetId)
        }
        val message = obj?.firstString("message")?.ifBlank { defaultMessage } ?: defaultMessage
        return LabHoldAck(
            targetId = targetId,
            isOwnerHeld = held,
            note = note,
            message = message,
        )
    }

    fun parseStagePowerAck(
        rawJson: String?,
        stageName: String,
        isWake: Boolean,
        appText: AppText,
    ): StagePowerAck {
        val obj = rawJson?.takeIf { it.isNotBlank() }?.let { raw ->
            runCatching { AtomicJsonFileSupport.json.parseToJsonElement(raw) }.getOrNull() as? JsonObject
        }
        val skippedOwnerHold = obj?.firstBoolean("skippedOwnerHold") ?: false
        val viewerAttached = obj?.firstBoolean("viewerAttached") ?: false
        val reclaimedMb = obj?.firstInt("reclaimedMemoryMb", "memoryReclaimedMb")
        val stateRaw = obj?.firstString("state")
        val resultingState = if (!stateRaw.isNullOrBlank()) {
            LabPowerState.fromWire(stateRaw, awakeFlag = isWake, onlineFlag = null, isOwnerHeld = skippedOwnerHold)
        } else if (isWake) {
            LabPowerState.RUNNING
        } else {
            LabPowerState.SLEEPING
        }

        val defaultMessage = when {
            skippedOwnerHold -> appText.get(R.string.lab_msg_power_skipped, stageName)
            isWake -> appText.get(R.string.lab_msg_wake_requested, stageName)
            reclaimedMb != null && reclaimedMb > 0 ->
                appText.get(R.string.lab_msg_slept_mb, stageName, reclaimedMb)
            else -> appText.get(R.string.lab_msg_slept, stageName)
        }
        val serverMsg = obj?.firstString("message").orEmpty()
        val message = when {
            serverMsg.isNotBlank() && !isWake &&
                !serverMsg.contains("memory", ignoreCase = true) &&
                !serverMsg.contains("памят", ignoreCase = true) ->
                appText.get(R.string.lab_msg_server_memory_freed, serverMsg)
            serverMsg.isNotBlank() -> serverMsg
            else -> defaultMessage
        }

        return StagePowerAck(
            stageName = stageName,
            isWake = isWake,
            resultingState = resultingState,
            message = message,
            reclaimedMemoryMb = reclaimedMb,
            skippedOwnerHold = skippedOwnerHold,
            viewerAttached = viewerAttached,
        )
    }

    fun parseScreenshotPayload(
        rawJson: String,
        targetId: String,
        targetName: String,
        fallbackUtc: String,
        appText: AppText,
    ): ScreenshotParseResult {
        val obj = runCatching {
            AtomicJsonFileSupport.json.parseToJsonElement(rawJson)
        }.getOrNull() as? JsonObject
            ?: return ScreenshotParseResult.Failure(appText.get(R.string.lab_msg_bad_screenshot))

        val secureWindow = obj.firstBoolean("secureWindow", "flagSecure") ?: false
        if (secureWindow) {
            return ScreenshotParseResult.Failure(
                message = appText.get(R.string.lab_msg_secure_window, targetName),
                isSecureWindow = true,
                canRetry = true,
            )
        }

        val errorText = obj.firstString("error", "errorMessage")
        val base64 = obj.firstString("imageBase64", "dataBase64", "base64", "pngBase64", "contentBase64")
        if (base64.isBlank()) {
            val message = errorText.ifBlank {
                obj.firstString("message").ifBlank { appText.get(R.string.lab_msg_empty_image) }
            }
            return ScreenshotParseResult.Failure(message = message, canRetry = true)
        }

        val mimeRaw = obj.firstString("mimeType", "contentType").lowercase(Locale.US)
        val mimeType = when {
            mimeRaw.isBlank() -> "image/png"
            mimeRaw == "image/jpg" -> "image/jpeg"
            mimeRaw in allowedMimeTypes -> mimeRaw
            else -> return ScreenshotParseResult.Failure(
                message = appText.get(R.string.lab_msg_bad_image_format, mimeRaw),
                canRetry = false,
            )
        }

        val decoded = runCatching { Base64Codec.decode(base64) }.getOrElse {
            return ScreenshotParseResult.Failure(
                message = appText.get(R.string.lab_msg_decode_failed),
                canRetry = true,
            )
        }
        if (decoded.isEmpty()) {
            return ScreenshotParseResult.Failure(
                message = appText.get(R.string.lab_msg_decoded_empty),
                canRetry = true,
            )
        }
        if (decoded.size > MAX_SCREENSHOT_BYTES) {
            return ScreenshotParseResult.Failure(
                message = appText.get(R.string.lab_msg_screenshot_too_big, MAX_SCREENSHOT_BYTES / (1024 * 1024)),
                canRetry = false,
            )
        }

        val width = (obj.firstInt("width", "pixelWidth") ?: 0).coerceAtLeast(0)
        val height = (obj.firstInt("height", "pixelHeight") ?: 0).coerceAtLeast(0)
        val capturedAt = obj.firstString("capturedAtUtc", "capturedAt").ifBlank { fallbackUtc }
        val resolvedTargetId = obj.firstString("target", "targetKey", "id").ifBlank { targetId }
        val resolvedName = obj.firstString("displayName", "name").ifBlank { targetName }

        return ScreenshotParseResult.Ok(
            StageScreenshotCapture(
                targetId = resolvedTargetId,
                targetName = resolvedName,
                imageBytes = decoded,
                mimeType = mimeType,
                width = width,
                height = height,
                capturedAtUtc = capturedAt,
                sizeBytes = decoded.size,
            ),
        )
    }

    private fun parseTarget(obj: JsonObject): LabTargetItem? {
        val targetId = obj.firstString("id", "key", "targetId").trim()
        if (targetId.isEmpty()) return null
        val displayName = obj.firstString("displayName", "name").ifBlank { targetId }
        val kindRaw = obj.firstString("kind", "group")
        val kind = LabTargetKind.fromWire(kindRaw, targetId)

        val leaseObj = obj["lease"] as? JsonObject
        val ownerHoldFlag = (obj.firstBoolean("ownerHold", "isOwnerHold", "isOwnerHeld") ?: false) ||
            (leaseObj?.firstBoolean("isOwnerHold", "ownerHold") ?: false)
        val ownerHoldNote = obj.firstString("ownerHoldNote", "holdNote")
            .ifBlank { if (ownerHoldFlag) leaseObj?.firstString("reason").orEmpty() else "" }

        val stateRaw = obj.firstString("state")
        val awakeFlag = obj.firstBoolean("awake")
        val onlineFlag = obj.firstBoolean("online")
        val state = LabPowerState.fromWire(stateRaw, awakeFlag, onlineFlag, ownerHoldFlag)

        val lease = parseLease(obj, leaseObj, ownerHoldFlag, ownerHoldNote)
        val resourceTags = obj.firstArray("tokens", "resourceTags").mapNotNull { el ->
            (el as? JsonPrimitive)?.takeIf { it.isString }?.content?.takeIf { it.isNotBlank() }
        }

        val supportsWakeSleep = obj.firstBoolean("supportsWakeSleep") ?: (kind == LabTargetKind.WINDOWS_STAGE)
        val supportsScreenshot = obj.firstBoolean("supportsScreenshot") ?: (kind != LabTargetKind.BROWSER_PROFILE)
        val isPersonalDevice = obj.firstBoolean("isPersonalDevice", "protected")
            ?: (kind == LabTargetKind.ANDROID_DEVICE)

        return LabTargetItem(
            targetId = targetId,
            displayName = displayName,
            kind = kind,
            state = state,
            isOwnerHeld = ownerHoldFlag,
            ownerHoldNote = ownerHoldNote,
            lease = lease,
            supportsWakeSleep = supportsWakeSleep,
            supportsScreenshot = supportsScreenshot,
            isPersonalDevice = isPersonalDevice,
            resolution = obj.firstString("resolution"),
            displayScale = obj.firstString("displayScale"),
            freeDiskText = obj.firstString("freeDiskText", "freeDisk"),
            deviceModel = obj.firstString("deviceModel", "model"),
            osVersion = obj.firstString("osVersion"),
            batteryPercent = obj.firstInt("batteryPercent"),
            diagnostic = obj.firstString("diagnostic", "message"),
            resourceTags = resourceTags,
        )
    }

    private fun parseLease(
        targetObj: JsonObject,
        leaseObj: JsonObject?,
        ownerHoldFlag: Boolean,
        ownerHoldNote: String,
    ): LabTargetLease? {
        if (leaseObj != null) {
            val owner = leaseObj.firstString("holder", "owner")
            val sessionId = leaseObj.firstString("sessionId")
            val projectKey = leaseObj.firstString("project", "projectKey")
            val ticketId = leaseObj.firstString("ticket", "ticketId")
            val reason = leaseObj.firstString("reason").ifBlank { if (ownerHoldFlag) ownerHoldNote else "" }
            val claimedAt = leaseObj.firstString("claimedAt", "claimedAtUtc")
            val explicitSeconds = leaseObj.firstLong("heldDurationSeconds")
                ?: leaseObj.firstDouble("ageMinutes")?.takeIf { it >= 0.0 }?.let { (it * 60.0).roundToLong() }
            val isStale = leaseObj.firstBoolean("isStale") ?: false
            val isHold = leaseObj.firstBoolean("isOwnerHold", "ownerHold") ?: ownerHoldFlag
            if (owner.isNotBlank() || sessionId.isNotBlank() || reason.isNotBlank() || isHold) {
                return LabTargetLease(
                    owner = owner,
                    sessionId = sessionId,
                    projectKey = projectKey,
                    ticketId = ticketId,
                    reason = reason,
                    claimedAtUtc = claimedAt,
                    heldDurationSeconds = explicitSeconds,
                    isStale = isStale,
                    isOwnerHold = isHold,
                )
            }
            return null
        }

        val flatOwner = targetObj.firstString("leaseOwner", "holder")
        val flatTicket = targetObj.firstString("leaseTicket", "ticket")
        val flatProject = targetObj.firstString("leaseProject", "project")
        val flatReason = targetObj.firstString("leaseReason").ifBlank { if (ownerHoldFlag) ownerHoldNote else "" }
        val flatSeconds = targetObj.firstLong("heldDurationSeconds")
            ?: targetObj.firstDouble("ageMinutes")?.takeIf { it >= 0.0 }?.let { (it * 60.0).roundToLong() }
        val flatStale = targetObj.firstBoolean("isStale", "leaseStale") ?: false
        val flatClaimed = targetObj.firstString("claimedAtUtc", "claimedAt")

        return if (flatOwner.isNotBlank() || flatTicket.isNotBlank() || flatReason.isNotBlank() || ownerHoldFlag) {
            LabTargetLease(
                owner = flatOwner,
                projectKey = flatProject,
                ticketId = flatTicket,
                reason = flatReason,
                claimedAtUtc = flatClaimed,
                heldDurationSeconds = flatSeconds,
                isStale = flatStale,
                isOwnerHold = ownerHoldFlag,
            )
        } else {
            null
        }
    }

    private fun parseResourcePools(array: JsonArray, appText: AppText): List<LabResourceUsage> {
        val out = mutableListOf<LabResourceUsage>()
        for (element in array) {
            val obj = element as? JsonObject ?: continue
            val poolName = obj.firstString("poolName", "pool", "name").trim()
            if (poolName.isEmpty()) continue
            val used = obj.firstInt("heldCount", "used", "count") ?: 0
            val capacity = obj.firstInt("capacity", "limit", "max") ?: 0
            val staleCount = obj.firstInt("staleCount") ?: 0
            out.add(
                LabResourceUsage(
                    poolName = poolName,
                    displayName = formatPoolLabel(poolName, appText),
                    used = used.coerceAtLeast(0),
                    capacity = capacity.coerceAtLeast(0),
                    staleCount = staleCount.coerceAtLeast(0),
                ),
            )
        }
        return out
    }

    private fun synthesizeResourcePools(targets: List<LabTargetItem>, appText: AppText): List<LabResourceUsage> {
        val counts = linkedMapOf<String, Int>()
        for (target in targets) {
            for (tag in target.resourceTags) {
                val pool = tag.substringBefore(':').trim().lowercase(Locale.US)
                if (pool.isNotEmpty()) {
                    counts[pool] = (counts[pool] ?: 0) + 1
                }
            }
        }
        return counts.map { (pool, used) ->
            LabResourceUsage(
                poolName = pool,
                displayName = formatPoolLabel(pool, appText),
                used = used,
                capacity = 0,
                staleCount = 0,
            )
        }
    }

    private fun formatPoolLabel(raw: String, appText: AppText): String {
        val trimmed = raw.trim().lowercase(Locale.US)
        return when (trimmed) {
            "build" -> appText.get(R.string.lab_pool_build)
            "emulator" -> appText.get(R.string.lab_kind_emulator)
            "stage" -> appText.get(R.string.lab_pool_stage)
            else -> trimmed.replaceFirstChar { ch ->
                if (ch.isLowerCase()) ch.titlecase(Locale.US) else ch.toString()
            }
        }
    }

    private fun JsonObject.firstString(vararg keys: String): String {
        for (key in keys) {
            val prim = this[key] as? JsonPrimitive ?: continue
            val value = if (prim.isString) prim.content else prim.toString().trim('"')
            if (value.isNotBlank() && !value.equals("null", ignoreCase = true)) {
                return value.trim()
            }
        }
        return ""
    }

    private fun JsonObject.firstBoolean(vararg keys: String): Boolean? {
        for (key in keys) {
            val prim = this[key] as? JsonPrimitive ?: continue
            prim.booleanOrNull?.let { return it }
            if (prim.isString) {
                when (prim.content.trim().lowercase(Locale.US)) {
                    "true", "1", "yes", "on" -> return true
                    "false", "0", "no", "off" -> return false
                }
            }
        }
        return null
    }

    private fun JsonObject.firstInt(vararg keys: String): Int? {
        for (key in keys) {
            val prim = this[key] as? JsonPrimitive ?: continue
            prim.intOrNull?.let { return it }
            if (prim.isString) prim.content.trim().toIntOrNull()?.let { return it }
        }
        return null
    }

    private fun JsonObject.firstLong(vararg keys: String): Long? {
        for (key in keys) {
            val prim = this[key] as? JsonPrimitive ?: continue
            prim.longOrNull?.let { return it }
            if (prim.isString) prim.content.trim().toLongOrNull()?.let { return it }
        }
        return null
    }

    private fun JsonObject.firstDouble(vararg keys: String): Double? {
        for (key in keys) {
            val prim = this[key] as? JsonPrimitive ?: continue
            prim.doubleOrNull?.let { return it }
            if (prim.isString) prim.content.trim().toDoubleOrNull()?.let { return it }
        }
        return null
    }

    private fun JsonObject.firstArray(vararg keys: String): JsonArray {
        for (key in keys) {
            val arr = this[key] as? JsonArray
            if (arr != null) return arr
        }
        return JsonArray(emptyList())
    }
}
