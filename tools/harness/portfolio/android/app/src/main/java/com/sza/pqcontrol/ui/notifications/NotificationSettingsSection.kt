package com.sza.pqcontrol.ui.notifications

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.R
import com.sza.pqcontrol.domain.notifications.AlertChannel
import com.sza.pqcontrol.domain.notifications.NotificationPermissionPolicy
import com.sza.pqcontrol.domain.notifications.NotificationSettings
import com.sza.pqcontrol.domain.notifications.QuietHoursConfig
import com.sza.pqcontrol.domain.notifications.QuietHoursEvaluator
import com.sza.pqcontrol.domain.notifications.SyncBackoffState
import com.sza.pqcontrol.ui.components.ButtonRank
import com.sza.pqcontrol.ui.components.PqActionButton
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun NotificationSettingsSection(
    settings: NotificationSettings,
    hasNotificationPermission: Boolean,
    permissionDeniedGuidance: String?,
    backoffState: SyncBackoffState,
    onSetAlertsEnabled: (Boolean) -> Unit,
    onRequestPermissionPrompt: () -> Unit,
    onOpenNotificationSettings: () -> Unit,
    onSetChannelEnabled: (AlertChannel, Boolean) -> Unit,
    onUpdateQuietHours: (QuietHoursConfig) -> Unit,
    onSetBackgroundSyncEnabled: (Boolean) -> Unit,
    onOpenBatterySettings: () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    Column(verticalArrangement = Arrangement.spacedBy(metrics.groupGap)) {
        AlertCard(title = stringResource(R.string.notif_section_title)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                    Text(
                        text = stringResource(R.string.notif_master_label),
                        style = MaterialTheme.typography.bodyMedium,
                        color = palette.textPrimary,
                    )
                    Text(
                        text = stringResource(R.string.notif_master_subtitle),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }
                Switch(
                    checked = settings.alertsEnabled && hasNotificationPermission,
                    onCheckedChange = onSetAlertsEnabled,
                )
            }

            if (!hasNotificationPermission) {
                Spacer(modifier = Modifier.height(6.dp))
                val guidance = permissionDeniedGuidance
                    ?: NotificationPermissionPolicy.deniedGuidance(permanentlyDenied = false)
                Text(
                    text = if (permissionDeniedGuidance != null) guidance else stringResource(R.string.notif_permission_prompt_note),
                    style = MaterialTheme.typography.bodySmall,
                    color = if (permissionDeniedGuidance != null) palette.warning else palette.textMuted,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                    verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
                ) {
                    PqActionButton(
                        label = stringResource(R.string.notif_action_enable_prompt),
                        rank = ButtonRank.PRIMARY,
                        onClick = onRequestPermissionPrompt,
                    )
                    if (permissionDeniedGuidance != null) {
                        PqActionButton(
                            label = stringResource(R.string.notif_action_open_settings),
                            onClick = onOpenNotificationSettings,
                        )
                    }
                }
            }

            HorizontalDivider(color = palette.border, modifier = Modifier.padding(vertical = 8.dp))

            Text(
                text = stringResource(R.string.notif_channels_heading),
                style = MaterialTheme.typography.titleSmall,
                color = palette.textPrimary,
            )
            AlertChannel.entries.forEach { channel ->
                Row(
                    modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                        Text(
                            text = channelDisplayLabel(channel),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.textPrimary,
                        )
                        Text(
                            text = channelDescriptionLabel(channel),
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.textMuted,
                        )
                    }
                    Switch(
                        checked = settings.isChannelEnabled(channel),
                        onCheckedChange = { enabled -> onSetChannelEnabled(channel, enabled) },
                    )
                }
            }
        }

        AlertCard(title = stringResource(R.string.notif_quiet_hours_title)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                    Text(
                        text = QuietHoursEvaluator.formatWindow(settings.quietHours),
                        style = MaterialTheme.typography.bodyMedium,
                        color = palette.textPrimary,
                    )
                    Text(
                        text = if (QuietHoursEvaluator.isMidnightWrapAround(settings.quietHours)) {
                            stringResource(R.string.notif_quiet_hours_wrap_note)
                        } else {
                            stringResource(R.string.notif_quiet_hours_same_day_note)
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }
                Switch(
                    checked = settings.quietHours.enabled,
                    onCheckedChange = { enabled ->
                        onUpdateQuietHours(settings.quietHours.copy(enabled = enabled))
                    },
                )
            }

            QuietTimeAdjustRow(
                label = stringResource(R.string.notif_quiet_start_label),
                minuteOfDay = settings.quietHours.startMinuteOfDay,
                onAdjust = { delta ->
                    onUpdateQuietHours(
                        settings.quietHours.copy(
                            startMinuteOfDay = shiftMinuteOfDay(settings.quietHours.startMinuteOfDay, delta),
                        ),
                    )
                },
            )
            QuietTimeAdjustRow(
                label = stringResource(R.string.notif_quiet_end_label),
                minuteOfDay = settings.quietHours.endMinuteOfDay,
                onAdjust = { delta ->
                    onUpdateQuietHours(
                        settings.quietHours.copy(
                            endMinuteOfDay = shiftMinuteOfDay(settings.quietHours.endMinuteOfDay, delta),
                        ),
                    )
                },
            )
        }

        AlertCard(title = stringResource(R.string.notif_sync_title)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                    Text(
                        text = stringResource(R.string.notif_sync_toggle_label),
                        style = MaterialTheme.typography.bodyMedium,
                        color = palette.textPrimary,
                    )
                    Text(
                        text = stringResource(
                            R.string.notif_sync_interval_summary,
                            backoffState.currentIntervalMinutes,
                            backoffState.consecutiveOfflineFailures,
                        ),
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }
                Switch(
                    checked = settings.backgroundSyncEnabled,
                    onCheckedChange = onSetBackgroundSyncEnabled,
                )
            }
            Text(
                text = stringResource(R.string.notif_battery_doze_note),
                style = MaterialTheme.typography.bodySmall,
                color = palette.textMuted,
            )
            PqActionButton(
                label = stringResource(R.string.notif_action_battery_settings),
                onClick = onOpenBatterySettings,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun QuietTimeAdjustRow(
    label: String,
    minuteOfDay: Int,
    onAdjust: (Int) -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(
            text = "$label: ${QuietHoursEvaluator.formatMinuteOfDay(minuteOfDay)}",
            style = MaterialTheme.typography.bodySmall,
            color = palette.textPrimary,
        )
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(metrics.buttonGap),
            verticalArrangement = Arrangement.spacedBy(metrics.buttonGap),
        ) {
            PqActionButton(label = "-1h", onClick = { onAdjust(-60) })
            PqActionButton(label = "-30m", onClick = { onAdjust(-30) })
            PqActionButton(label = "+30m", onClick = { onAdjust(30) })
            PqActionButton(label = "+1h", onClick = { onAdjust(60) })
        }
    }
}

@Composable
private fun AlertCard(
    title: String,
    content: @Composable () -> Unit,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = palette.surfaceRaised,
        border = BorderStroke(metrics.borderWidth, palette.border),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall,
                color = palette.textPrimary,
            )
            content()
        }
    }
}

private fun shiftMinuteOfDay(minuteOfDay: Int, deltaMinutes: Int): Int =
    ((minuteOfDay + deltaMinutes) % 1440 + 1440) % 1440

@Composable
private fun channelDisplayLabel(channel: AlertChannel): String = when (channel) {
    AlertChannel.RED_NIGHTLY -> stringResource(R.string.notif_channel_red_nightly)
    AlertChannel.STALLED_WORKERS -> stringResource(R.string.notif_channel_stalled_workers)
    AlertChannel.PROVIDER_LIMITS -> stringResource(R.string.notif_channel_provider_limits)
    AlertChannel.STORE_CRASH_ALERTS -> stringResource(R.string.notif_channel_store_crash)
    AlertChannel.BUILD_READY -> stringResource(R.string.notif_channel_build_ready)
    AlertChannel.SESSION_WAITING_REPLY -> stringResource(R.string.notif_channel_session_waiting)
    AlertChannel.OWNER_QUESTIONS_APPROVALS -> stringResource(R.string.notif_channel_owner_questions)
}

@Composable
private fun channelDescriptionLabel(channel: AlertChannel): String = when (channel) {
    AlertChannel.RED_NIGHTLY -> stringResource(R.string.notif_channel_red_nightly_desc)
    AlertChannel.STALLED_WORKERS -> stringResource(R.string.notif_channel_stalled_workers_desc)
    AlertChannel.PROVIDER_LIMITS -> stringResource(R.string.notif_channel_provider_limits_desc)
    AlertChannel.STORE_CRASH_ALERTS -> stringResource(R.string.notif_channel_store_crash_desc)
    AlertChannel.BUILD_READY -> stringResource(R.string.notif_channel_build_ready_desc)
    AlertChannel.SESSION_WAITING_REPLY -> stringResource(R.string.notif_channel_session_waiting_desc)
    AlertChannel.OWNER_QUESTIONS_APPROVALS -> stringResource(R.string.notif_channel_owner_questions_desc)
}
