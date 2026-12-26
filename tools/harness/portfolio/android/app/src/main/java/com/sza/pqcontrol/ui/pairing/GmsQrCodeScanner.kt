package com.sza.pqcontrol.ui.pairing

import android.content.Context
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning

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
            onError("Сервисы Google Play недоступны. Вставьте ссылку привязки вручную.")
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
                        ?: "Не удалось запустить сканер QR-кода. Вставьте ссылку вручную.",
                )
                return
            }
        scanner.startScan()
            .addOnSuccessListener { barcode ->
                val raw = barcode.rawValue?.trim().orEmpty()
                if (raw.isNotEmpty()) {
                    onScanned(raw)
                } else {
                    onError("В QR-коде не найдена ссылка привязки.")
                }
            }
            .addOnCanceledListener {
                // User cancelled; keep the dialog open without error.
            }
            .addOnFailureListener { error ->
                onError(
                    error.message?.takeIf { it.isNotBlank() }
                        ?: "Не удалось отсканировать QR-код. Попробуйте ещё раз или вставьте ссылку.",
                )
            }
    }
}
