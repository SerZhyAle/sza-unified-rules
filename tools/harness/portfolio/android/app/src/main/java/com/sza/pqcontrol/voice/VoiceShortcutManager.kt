package com.sza.pqcontrol.voice

import android.content.Context
import android.content.Intent
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import com.sza.pqcontrol.MainActivity
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.voice.VoiceEntryIntentContract
import com.sza.pqcontrol.domain.voice.VoiceEntrySource

object VoiceShortcutManager {
    fun createShortcutIntent(context: Context): Intent =
        Intent(context, MainActivity::class.java).apply {
            action = VoiceEntryIntentContract.ACTION_QUICK_VOICE_CAPTURE
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP
            VoiceEntryIntentContract.buildQuickCaptureExtras(
                source = VoiceEntrySource.SHORTCUT,
                autoStart = true,
                instantSend = true,
            ).forEach { (key, value) ->
                putExtra(key, value)
            }
        }

    /**
     * Pushes a dynamic shortcut pointing to this build's packageName so both release
     * (com.sza.pqcontrol) and debug (com.sza.pqcontrol.debug) variants launch cleanly.
     */
    fun publishDynamicShortcut(context: Context): Boolean {
        val shortcut = ShortcutInfoCompat.Builder(context, VoiceEntryIntentContract.SHORTCUT_ID_DICTATE_TASK)
            .setShortLabel(context.getString(R.string.shortcut_dictate_task_short))
            .setLongLabel(context.getString(R.string.shortcut_dictate_task_long))
            .setIcon(IconCompat.createWithResource(context, R.drawable.ic_voice_mic))
            .setIntent(createShortcutIntent(context))
            .build()
        return runCatching {
            ShortcutManagerCompat.pushDynamicShortcut(context, shortcut)
            true
        }.getOrDefault(false)
    }
}
