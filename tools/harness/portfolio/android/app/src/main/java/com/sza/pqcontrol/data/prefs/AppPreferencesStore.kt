package com.sza.pqcontrol.data.prefs

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.sza.pqcontrol.data.storage.AtomicJsonFileSupport
import com.sza.pqcontrol.domain.notifications.NotificationSettings
import com.sza.pqcontrol.domain.voice.VoiceUndoWindowConfig
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map

enum class ThemeMode {
    SYSTEM,
    LIGHT,
    DARK,
}

enum class UiSizeProfile {
    COMPACT,
    ORDINARY,
    LARGE,
}

data class AppPreferences(
    val themeMode: ThemeMode = ThemeMode.SYSTEM,
    val uiSizeProfile: UiSizeProfile = UiSizeProfile.ORDINARY,
    val notificationSettings: NotificationSettings = NotificationSettings(),
    val voiceUndoWindowSeconds: Int = VoiceUndoWindowConfig.DEFAULT_SECONDS,
)

interface AppPreferencesStore {
    val preferences: Flow<AppPreferences>
    suspend fun setThemeMode(mode: ThemeMode)
    suspend fun setUiSizeProfile(profile: UiSizeProfile)
    suspend fun setNotificationSettings(settings: NotificationSettings)
    suspend fun setVoiceUndoWindowSeconds(seconds: Int) {}
}

private val Context.pqControlDataStore: DataStore<Preferences> by preferencesDataStore(
    name = "pq_control_preferences",
)

class DataStoreAppPreferencesStore(
    private val context: Context,
) : AppPreferencesStore {
    private object Keys {
        val themeMode = stringPreferencesKey("theme_mode")
        val uiSizeProfile = stringPreferencesKey("ui_size_profile")
        val notificationSettingsJson = stringPreferencesKey("notification_settings_json")
        val voiceUndoWindowSeconds = intPreferencesKey("voice_undo_window_seconds")
    }

    override val preferences: Flow<AppPreferences> = context.pqControlDataStore.data.map { prefs ->
        val theme = prefs[Keys.themeMode]
            ?.let { raw -> runCatching { ThemeMode.valueOf(raw) }.getOrNull() }
            ?: ThemeMode.SYSTEM
        val size = prefs[Keys.uiSizeProfile]
            ?.let { raw -> runCatching { UiSizeProfile.valueOf(raw) }.getOrNull() }
            ?: UiSizeProfile.ORDINARY
        val notifSettings = prefs[Keys.notificationSettingsJson]
            ?.let { raw ->
                runCatching {
                    AtomicJsonFileSupport.json.decodeFromString(NotificationSettings.serializer(), raw)
                }.getOrNull()
            }
            ?: NotificationSettings()
        val undoSeconds = prefs[Keys.voiceUndoWindowSeconds]
            ?.let { VoiceUndoWindowConfig.clampSeconds(it) }
            ?: VoiceUndoWindowConfig.DEFAULT_SECONDS
        AppPreferences(
            themeMode = theme,
            uiSizeProfile = size,
            notificationSettings = notifSettings,
            voiceUndoWindowSeconds = undoSeconds,
        )
    }

    override suspend fun setThemeMode(mode: ThemeMode) {
        context.pqControlDataStore.edit { prefs ->
            prefs[Keys.themeMode] = mode.name
        }
    }

    override suspend fun setUiSizeProfile(profile: UiSizeProfile) {
        context.pqControlDataStore.edit { prefs ->
            prefs[Keys.uiSizeProfile] = profile.name
        }
    }

    override suspend fun setNotificationSettings(settings: NotificationSettings) {
        val encoded = AtomicJsonFileSupport.json.encodeToString(NotificationSettings.serializer(), settings)
        context.pqControlDataStore.edit { prefs ->
            prefs[Keys.notificationSettingsJson] = encoded
        }
    }

    override suspend fun setVoiceUndoWindowSeconds(seconds: Int) {
        val clamped = VoiceUndoWindowConfig.clampSeconds(seconds)
        context.pqControlDataStore.edit { prefs ->
            prefs[Keys.voiceUndoWindowSeconds] = clamped
        }
    }
}
