package com.sza.pqcontrol.ui.pairing

import android.content.Context
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import com.sza.pqcontrol.R

/**
 * Google Play services Code Scanner implementation of [QrScannerSeam].
 * Keeps AndroidManifest.xml free of CAMERA permission; unavailable devices fall back to paste/manual entry.
 */
class GmsQrCodeScanner(
    private val context: Context,
) : QrScannerSeam {
    override val isAvailable: Boolean
        get() = runCatching {
            GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context) == ConnectionResult.SUCCESS
        }.getOrDefault(false)

    override fun launchScanner(onScanned: (String) -> Unit) {
        launchScanner(onScanned = onScanned, onError = {})
    }

    override fun launchScanner(
        onScanned: (String) -> Unit,
        onError: (String) -> Unit,
    ) {
        if (!isAvailable) {
            onError(context.getString(R.string.pairing_qr_gms_unavailable))
            return
        }
        val options = GmsBarcodeScannerOptions.Builder()
            .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
            .enableAutoZoom()
            .build()
        val scanner = runCatching { GmsBarcodeScanning.getClient(context, options) }
            .getOrElse { error ->
                onError(
                    error.message?.takeIf { it.isNotBlank() }
                        ?: context.getString(R.string.pairing_qr_scanner_start_failed),
                )
                return
            }
        scanner.startScan()
            .addOnSuccessListener { barcode ->
                val raw = barcode.rawValue?.trim().orEmpty()
                if (raw.isNotEmpty()) {
                    onScanned(raw)
                } else {
                    onError(context.getString(R.string.pairing_qr_no_link_found))
                }
            }
            .addOnCanceledListener {
                // User cancelled; keep the dialog open without error.
            }
            .addOnFailureListener { error ->
                onError(
                    error.message?.takeIf { it.isNotBlank() }
                        ?: context.getString(R.string.pairing_qr_scan_failed),
                )
            }
    }
}
