package com.sza.pqcontrol.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.sza.pqcontrol.domain.model.OfflineBannerKind
import com.sza.pqcontrol.domain.model.OfflineBannerState
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

@Composable
fun OfflineStatusBanner(
    banner: OfflineBannerState,
    modifier: Modifier = Modifier,
) {
    if (banner.kind == OfflineBannerKind.HIDDEN) return

    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current

    val isOffline = banner.kind == OfflineBannerKind.OFFLINE_CACHED ||
        banner.kind == OfflineBannerKind.OFFLINE_EMPTY
    val accentColor = if (isOffline) palette.warning else palette.info
    val icon = if (isOffline) Icons.Outlined.CloudOff else Icons.Outlined.Sync

    Surface(
        modifier = modifier.fillMaxWidth(),
        color = palette.surfaceSunken,
        border = BorderStroke(metrics.borderWidth, accentColor),
        shape = RoundedCornerShape(metrics.cornerRadius),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = banner.headline,
                tint = accentColor,
            )
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = banner.headline,
                    style = MaterialTheme.typography.labelLarge,
                    color = palette.textPrimary,
                )
                if (!banner.detail.isNullOrBlank()) {
                    Text(
                        text = banner.detail,
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.textMuted,
                    )
                }
            }
        }
    }
}
