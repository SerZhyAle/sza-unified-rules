package com.sza.pqcontrol.voice

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.sza.pqcontrol.MainActivity
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.voice.VoiceEntryIntentContract
import com.sza.pqcontrol.domain.voice.VoiceEntrySource

class VoiceTaskTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        val tile = qsTile ?: return
        tile.label = getString(R.string.tile_voice_task_label)
        tile.state = Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getString(R.string.tile_voice_task_subtitle)
        }
        tile.updateTile()
    }

    override fun onClick() {
        super.onClick()
        val launchAction = Runnable {
            val intent = Intent(this, MainActivity::class.java).apply {
                action = VoiceEntryIntentContract.ACTION_QUICK_VOICE_CAPTURE
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
                VoiceEntryIntentContract.buildQuickCaptureExtras(
                    source = VoiceEntrySource.QUICK_SETTINGS_TILE,
                    autoStart = true,
                    instantSend = true,
                ).forEach { (key, value) ->
                    putExtra(key, value)
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val pendingIntent = PendingIntent.getActivity(
                    this,
                    TILE_REQUEST_CODE,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                startActivityAndCollapse(pendingIntent)
            } else {
                startActivityAndCollapseLegacy(intent)
            }
        }
        if (isLocked) {
            unlockAndRun(launchAction)
        } else {
            launchAction.run()
        }
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    @Suppress("DEPRECATION")
    private fun startActivityAndCollapseLegacy(intent: Intent) {
        startActivityAndCollapse(intent)
    }

    companion object {
        private const val TILE_REQUEST_CODE = 4017
    }
}
