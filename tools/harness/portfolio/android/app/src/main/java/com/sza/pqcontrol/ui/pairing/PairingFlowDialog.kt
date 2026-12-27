package com.sza.pqcontrol.ui.pairing

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.BuildConfig
import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.bridge.PairingParseResult
import com.sza.pqcontrol.data.bridge.PairingPayloadParser
import com.sza.pqcontrol.domain.model.PairingPayload
import com.sza.pqcontrol.domain.text.AppText
import com.sza.pqcontrol.ui.components.ButtonBehavior
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.text.rememberAppText
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

/**
 * Optional camera QR scanner seam so the core companion app keeps normal-only manifest permissions.
 */
interface QrScannerSeam {
    val isAvailable: Boolean
    fun launchScanner(onScanned: (String) -> Unit)

    fun launchScanner(
        onScanned: (String) -> Unit,
        onError: (String) -> Unit,
    ) {
        launchScanner(onScanned)
    }
}

sealed interface ScanPairingOutcome {
    data class ReadyToPair(val payload: PairingPayload) : ScanPairingOutcome
    data class Expired(val message: String) : ScanPairingOutcome
    data class Invalid(val message: String) : ScanPairingOutcome
}

object PairingScanFlow {
    fun expiredMessage(appText: AppText): String =
        appText.get(R.string.pairing_error_qr_expired)

    fun handleScannedText(
        scannedRaw: String,
        appText: AppText,
        nowEpochSec: Long = System.currentTimeMillis() / 1000L,
    ): ScanPairingOutcome = when (val parsed = PairingPayloadParser.parseUri(scannedRaw, appText, nowEpochSec)) {
        is PairingParseResult.Valid -> ScanPairingOutcome.ReadyToPair(parsed.payload)
        is PairingParseResult.Expired -> ScanPairingOutcome.Expired(expiredMessage(appText))
        is PairingParseResult.Invalid -> ScanPairingOutcome.Invalid(parsed.reason)
    }

    fun launchAndPair(
        scanner: QrScannerSeam?,
        appText: AppText,
        nowEpochSec: Long = System.currentTimeMillis() / 1000L,
        onScannedRaw: (String) -> Unit = {},
        onPairNow: (PairingPayload) -> Unit,
        onError: (String) -> Unit,
    ): Boolean {
        if (scanner == null || !scanner.isAvailable) return false
        scanner.launchScanner(
            onScanned = { scanned ->
                onScannedRaw(scanned)
                when (val outcome = handleScannedText(scanned, appText, nowEpochSec)) {
                    is ScanPairingOutcome.ReadyToPair -> onPairNow(outcome.payload)
                    is ScanPairingOutcome.Expired -> onError(outcome.message)
                    is ScanPairingOutcome.Invalid -> onError(outcome.message)
                }
            },
            onError = onError,
        )
        return true
    }
}

enum class PairingEntryMode {
    QR_URI,
    MANUAL,
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun GuidedPairingDialog(
    pairingInProgress: Boolean,
    pairingError: String?,
    qrScanner: QrScannerSeam? = null,
    onDismiss: () -> Unit,
    onSubmitPayload: (PairingPayload) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val appText = rememberAppText()

    val canScanQr = qrScanner?.isAvailable == true
    val hasDefaultEndpoint = BuildConfig.DEFAULT_PORT.isNotBlank() &&
        (BuildConfig.DEFAULT_PUBLIC_HOST.isNotBlank() || BuildConfig.DEFAULT_LAN_ADDRESS.isNotBlank())
    var showAdvanced by remember(canScanQr, hasDefaultEndpoint) {
        mutableStateOf(!canScanQr || hasDefaultEndpoint)
    }
    var entryMode by remember {
        mutableStateOf(if (hasDefaultEndpoint) PairingEntryMode.MANUAL else PairingEntryMode.QR_URI)
    }
    var qrUriText by remember { mutableStateOf("") }
    var publicHost by remember { mutableStateOf(BuildConfig.DEFAULT_PUBLIC_HOST) }
    var lanAddress by remember { mutableStateOf(BuildConfig.DEFAULT_LAN_ADDRESS) }
    var portText by remember { mutableStateOf(BuildConfig.DEFAULT_PORT) }
    var certFingerprint by remember { mutableStateOf(BuildConfig.DEFAULT_CERT_FINGERPRINT) }
    var pairingCode by remember { mutableStateOf("") }
    var localError by remember { mutableStateOf<String?>(null) }

    val liveQrPreview = remember(qrUriText, appText) {
        if (qrUriText.isBlank()) null else PairingPayloadParser.parseUri(qrUriText, appText)
    }

    AlertDialog(
        onDismissRequest = { if (!pairingInProgress) onDismiss() },
        containerColor = palette.surfaceRaised,
        title = {
            Text(
                text = stringResource(R.string.pairing_dialog_title),
                color = palette.textPrimary,
            )
        },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(
                    text = stringResource(R.string.pairing_guide_heading),
                    style = MaterialTheme.typography.titleSmall,
                    color = palette.textPrimary,
                )
                Text(
                    text = stringResource(R.string.pairing_guide_step_1),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
                Text(
                    text = stringResource(R.string.pairing_guide_step_2),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )
                Text(
                    text = stringResource(R.string.pairing_guide_step_3),
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.textMuted,
                )

                if (canScanQr) {
                    PqActionButton(
                        label = stringResource(R.string.pairing_scan_qr),
                        rank = ButtonRank.PRIMARY,
                        icon = Icons.Outlined.QrCodeScanner,
                        enabled = !pairingInProgress,
                        onClick = {
                            localError = null
                            PairingScanFlow.launchAndPair(
                                scanner = qrScanner,
                                appText = appText,
                                onScannedRaw = { qrUriText = it },
                                onPairNow = { payload ->
                                    localError = null
                                    onSubmitPayload(payload)
                                },
                                onError = { msg -> localError = msg },
                            )
                        },
                    )
                    PqActionButton(
                        label = stringResource(
                            if (showAdvanced) R.string.pairing_advanced_hide else R.string.pairing_advanced_show,
                        ),
                        enabled = !pairingInProgress,
                        onClick = {
                            showAdvanced = !showAdvanced
                            localError = null
                        },
                    )
                }

                if (showAdvanced) {
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                        verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    ) {
                        PqActionButton(
                            label = stringResource(R.string.pairing_mode_qr),
                            behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                            isSelected = entryMode == PairingEntryMode.QR_URI,
                            enabled = !pairingInProgress,
                            onClick = {
                                entryMode = PairingEntryMode.QR_URI
                                localError = null
                            },
                        )
                        PqActionButton(
                            label = stringResource(R.string.pairing_mode_manual),
                            behavior = ButtonBehavior.EXCLUSIVE_CHOICE,
                            isSelected = entryMode == PairingEntryMode.MANUAL,
                            enabled = !pairingInProgress,
                            onClick = {
                                entryMode = PairingEntryMode.MANUAL
                                localError = null
                            },
                        )
                    }

                    if (entryMode == PairingEntryMode.QR_URI) {
                        OutlinedTextField(
                            value = qrUriText,
                            onValueChange = {
                                qrUriText = it
                                localError = null
                            },
                            label = { Text(stringResource(R.string.pairing_qr_uri_label)) },
                            placeholder = { Text(stringResource(R.string.pairing_qr_uri_hint)) },
                            minLines = 2,
                            enabled = !pairingInProgress,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        when (liveQrPreview) {
                            is PairingParseResult.Valid -> {
                                val p = liveQrPreview.payload
                                val endpoints = listOfNotNull(
                                    p.lanAddress.takeIf { it.isNotBlank() }?.let { "LAN $it" },
                                    p.publicHost.takeIf { it.isNotBlank() }?.let { "WAN $it" },
                                ).joinToString(" | ")
                                Text(
                                    text = stringResource(
                                        R.string.pairing_qr_preview_ready,
                                        endpoints,
                                        p.port,
                                        p.certSha256Fingerprint.take(12),
                                    ),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = palette.success,
                                )
                            }

                            is PairingParseResult.Expired -> {
                                Text(
                                    text = stringResource(R.string.pairing_error_expired),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = palette.danger,
                                )
                            }

                            is PairingParseResult.Invalid -> {
                                Text(
                                    text = liveQrPreview.reason,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = palette.warning,
                                )
                            }

                            null -> Unit
                        }
                    } else {
                        OutlinedTextField(
                            value = publicHost,
                            onValueChange = {
                                publicHost = it
                                localError = null
                            },
                            label = { Text(stringResource(R.string.pairing_field_public_host)) },
                            singleLine = true,
                            enabled = !pairingInProgress,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = lanAddress,
                            onValueChange = {
                                lanAddress = it
                                localError = null
                            },
                            label = { Text(stringResource(R.string.pairing_field_lan_address)) },
                            singleLine = true,
                            enabled = !pairingInProgress,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = portText,
                            onValueChange = {
                                portText = it
                                localError = null
                            },
                            label = { Text(stringResource(R.string.pairing_field_port)) },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            enabled = !pairingInProgress,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = certFingerprint,
                            onValueChange = {
                                certFingerprint = it
                                localError = null
                            },
                            label = { Text(stringResource(R.string.pairing_field_fingerprint)) },
                            singleLine = true,
                            enabled = !pairingInProgress,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = pairingCode,
                            onValueChange = {
                                pairingCode = it
                                localError = null
                            },
                            label = { Text(stringResource(R.string.pairing_field_code)) },
                            singleLine = true,
                            enabled = !pairingInProgress,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }

                if (pairingInProgress) {
                    Text(
                        text = stringResource(R.string.pairing_in_progress),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.info,
                    )
                }
                val visibleError = localError ?: pairingError
                // The live link preview already prints its own parse error; never show the same text twice.
                val previewError = (liveQrPreview as? PairingParseResult.Invalid)?.reason
                    ?.takeIf { showAdvanced && entryMode == PairingEntryMode.QR_URI }
                if (!visibleError.isNullOrBlank() && visibleError != previewError) {
                    Text(
                        text = visibleError,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.danger,
                    )
                }
            }
        },
        dismissButton = {
            PqActionButton(
                label = stringResource(R.string.action_cancel),
                enabled = !pairingInProgress,
                onClick = onDismiss,
            )
        },
        confirmButton = {
            if (showAdvanced) {
                PqActionButton(
                    label = stringResource(R.string.pairing_action_pair_now),
                    rank = ButtonRank.PRIMARY,
                    enabled = !pairingInProgress,
                    onClick = {
                        val result = if (entryMode == PairingEntryMode.QR_URI) {
                            PairingPayloadParser.parseUri(qrUriText, appText)
                        } else {
                            val spkiPin = if (certFingerprint.trim().equals(BuildConfig.DEFAULT_CERT_FINGERPRINT, ignoreCase = true)) {
                                BuildConfig.DEFAULT_SPKI_FINGERPRINT
                            } else {
                                ""
                            }
                            PairingPayloadParser.validateManualInput(
                                publicHost = publicHost,
                                lanAddress = lanAddress,
                                portText = portText,
                                certFingerprint = certFingerprint,
                                spkiFingerprint = spkiPin,
                                pairingCode = pairingCode,
                                appText = appText,
                            )
                        }
                        when (result) {
                            is PairingParseResult.Valid -> {
                                localError = null
                                onSubmitPayload(result.payload)
                            }

                            is PairingParseResult.Expired -> {
                                localError = PairingScanFlow.expiredMessage(appText)
                            }

                            is PairingParseResult.Invalid -> {
                                localError = result.reason
                            }
                        }
                    },
                )
            }
        },
    )
}
