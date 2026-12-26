package com.sza.pqcontrol.voice

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.sza.pqcontrol.MainActivity
import com.sza.pqcontrol.R
import com.sza.pqcontrol.data.notifications.AndroidNotificationPoster
import com.sza.pqcontrol.domain.voice.VoiceDeliveryConfirmation
import com.sza.pqcontrol.domain.voice.VoiceEntryIntentContract

class VoiceDeliveryNotificationPoster(
    private val context: Context,
) {
    /**
     * Posts a delivery confirmation notification using the dedicated voice-delivery channel.
     * Never requests POST_NOTIFICATIONS permission on its own; skips quietly when not granted.
     */
    @SuppressLint("MissingPermission")
    fun post(confirmation: VoiceDeliveryConfirmation): Boolean {
        ensureChannelCreated(context)
        if (!AndroidNotificationPoster.hasPostNotificationsPermission(context)) {
            return false
        }
        val intent = Intent(context, MainActivity::class.java).apply {
            action = VoiceEntryIntentContract.ACTION_OPEN_VOICE_DELIVERY
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            VoiceEntryIntentContract.buildDeliveryExtras(confirmation.tapTarget).forEach { (key, value) ->
                putExtra(key, value)
            }
        }
        val notificationId = stableDeliveryNotificationId(confirmation.packetId)
        val pendingIntent = PendingIntent.getActivity(
            context,
            notificationId,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_voice_mic)
            .setContentTitle(confirmation.headline)
            .setContentText(confirmation.detail)
            .setStyle(NotificationCompat.BigTextStyle().bigText(confirmation.detail))
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build()

        return runCatching {
            NotificationManagerCompat.from(context).notify(notificationId, notification)
            true
        }.getOrDefault(false)
    }

    companion object {
        const val CHANNEL_ID = "pq_voice_delivery"
        const val CHANNEL_NAME = "Доставка голосовых задач"
        const val CHANNEL_DESCRIPTION = "Подтверждает, когда надиктованная задача оформлена как тикет или поставлена в офлайн-очередь."

        fun ensureChannelCreated(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            val channel = NotificationChannel(
                CHANNEL_ID,
                CHANNEL_NAME,
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = CHANNEL_DESCRIPTION
            }
            manager.createNotificationChannel(channel)
        }

        fun stableDeliveryNotificationId(packetId: String): Int {
            var hash = 2166136261L.toInt()
            for (ch in "voice|$packetId") {
                hash = hash xor ch.code
                hash *= 16777619
            }
            return (hash and 0x7FFF_FFFF).let { if (it == 0) 4018 else it }
        }
    }
}
