package com.sza.pqcontrol.data.notifications

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.sza.pqcontrol.MainActivity
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.notifications.AlertCandidate
import com.sza.pqcontrol.domain.notifications.AlertChannel
import com.sza.pqcontrol.domain.notifications.AlertImportance
import com.sza.pqcontrol.domain.notifications.AlertIntentContract
import com.sza.pqcontrol.domain.notifications.NotificationPoster

class AndroidNotificationPoster(
    private val context: Context,
) : NotificationPoster {
    @SuppressLint("MissingPermission")
    override fun post(alert: AlertCandidate): Boolean {
        ensureChannelsCreated(context)
        if (!hasPostNotificationsPermission(context)) {
            return false
        }
        val intent = Intent(context, MainActivity::class.java).apply {
            action = AlertIntentContract.ACTION_OPEN_ALERT
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            AlertIntentContract.toExtrasMap(alert.channel, alert.deepLink).forEach { (key, value) ->
                putExtra(key, value)
            }
        }
        val pendingIntent = PendingIntent.getActivity(
            context,
            alert.notificationId,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val priority = when (alert.channel.importance) {
            AlertImportance.HIGH -> NotificationCompat.PRIORITY_HIGH
            AlertImportance.DEFAULT -> NotificationCompat.PRIORITY_DEFAULT
        }
        val notification = NotificationCompat.Builder(context, alert.channel.channelId)
            .setSmallIcon(R.drawable.ic_notification_pq)
            .setContentTitle(alert.title)
            .setContentText(alert.body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(alert.body))
            .setPriority(priority)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build()

        return runCatching {
            NotificationManagerCompat.from(context).notify(alert.notificationId, notification)
            true
        }.getOrDefault(false)
    }

    companion object {
        fun ensureChannelsCreated(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            val channels = AlertChannel.entries.map { spec ->
                val importance = when (spec.importance) {
                    AlertImportance.HIGH -> NotificationManager.IMPORTANCE_HIGH
                    AlertImportance.DEFAULT -> NotificationManager.IMPORTANCE_DEFAULT
                }
                NotificationChannel(spec.channelId, context.getString(spec.displayNameRes), importance).apply {
                    description = context.getString(spec.descriptionRes)
                }
            }
            manager.createNotificationChannels(channels)
        }

        fun hasPostNotificationsPermission(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                return true
            }
            return ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        }
    }
}
