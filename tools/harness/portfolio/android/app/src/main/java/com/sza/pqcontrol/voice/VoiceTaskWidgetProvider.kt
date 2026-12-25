package com.sza.pqcontrol.voice

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import com.sza.pqcontrol.MainActivity
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.voice.VoiceEntryIntentContract
import com.sza.pqcontrol.domain.voice.VoiceEntrySource

class VoiceTaskWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val statusFallback = context.getString(R.string.widget_voice_task_subtitle)
        for (appWidgetId in appWidgetIds) {
            appWidgetManager.updateAppWidget(appWidgetId, buildRemoteViews(context, statusFallback))
        }
    }

    companion object {
        private const val WIDGET_REQUEST_CODE = 4016

        fun createLaunchIntent(context: Context): Intent =
            Intent(context, MainActivity::class.java).apply {
                action = VoiceEntryIntentContract.ACTION_QUICK_VOICE_CAPTURE
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
                VoiceEntryIntentContract.buildQuickCaptureExtras(
                    source = VoiceEntrySource.WIDGET,
                    autoStart = true,
                    instantSend = true,
                ).forEach { (key, value) ->
                    putExtra(key, value)
                }
            }

        private fun buildRemoteViews(context: Context, statusText: String): RemoteViews {
            val launchIntent = createLaunchIntent(context)
            val pendingIntent = PendingIntent.getActivity(
                context,
                WIDGET_REQUEST_CODE,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            return RemoteViews(context.packageName, R.layout.widget_voice_task).apply {
                setTextViewText(R.id.widget_voice_status, statusText)
                setOnClickPendingIntent(R.id.widget_voice_root, pendingIntent)
            }
        }

        fun updateAllWidgets(context: Context, statusText: String? = null) {
            val manager = AppWidgetManager.getInstance(context) ?: return
            val component = ComponentName(context, VoiceTaskWidgetProvider::class.java)
            val ids = manager.getAppWidgetIds(component)
            if (ids == null || ids.isEmpty()) return
            val text = statusText?.takeIf { it.isNotBlank() }
                ?: context.getString(R.string.widget_voice_task_subtitle)
            val views = buildRemoteViews(context, text)
            for (id in ids) {
                manager.updateAppWidget(id, views)
            }
        }
    }
}
