package com.sza.pqcontrol.data.notifications

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings

/**
 * Optional one-tap links to Android system settings so the owner can tune alert latency
 * or re-enable notifications without adding REQUEST_IGNORE_BATTERY_OPTIMIZATIONS.
 */
object BatteryOptimizationNavigator {
    fun createBatteryOptimizationSettingsIntent(context: Context): Intent {
        val batteryListIntent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
        return if (batteryListIntent.resolveActivity(context.packageManager) != null) {
            batteryListIntent
        } else {
            createAppDetailsIntent(context)
        }
    }

    fun createAppNotificationSettingsIntent(context: Context): Intent {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            }
            if (intent.resolveActivity(context.packageManager) != null) {
                return intent
            }
        }
        return createAppDetailsIntent(context)
    }

    private fun createAppDetailsIntent(context: Context): Intent = Intent(
        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
        Uri.fromParts("package", context.packageName, null),
    )
}
