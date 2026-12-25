package com.sza.pqcontrol.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import com.sza.pqcontrol.ui.theme.LocalPqMetrics
import com.sza.pqcontrol.ui.theme.LocalPqPalette

/**
 * Separates command behavior from visual rank per BUTTONS section 2.2.
 */
enum class ButtonBehavior {
    IMMEDIATE,
    PARAMETERIZED,
    MENU,
    CHILD_NAVIGATION,
    DISCLOSURE,
    TOGGLE,
    EXCLUSIVE_CHOICE,
    HELP,
    EXTERNAL_NAVIGATION,
}

enum class ButtonRank {
    PRIMARY,
    ORDINARY,
    SECONDARY,
    DESTRUCTIVE,
}

@Composable
fun PqActionButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    behavior: ButtonBehavior = ButtonBehavior.IMMEDIATE,
    rank: ButtonRank = ButtonRank.ORDINARY,
    enabled: Boolean = true,
    isSelected: Boolean = false,
    icon: ImageVector? = null,
) {
    val palette = LocalPqPalette.current
    val metrics = LocalPqMetrics.current
    val shape = RoundedCornerShape(metrics.cornerRadius)

    val containerColor: Color = when {
        !enabled -> palette.surfaceSunken
        isSelected && rank == ButtonRank.ORDINARY -> palette.surfaceSelected
        rank == ButtonRank.PRIMARY -> palette.accent
        rank == ButtonRank.DESTRUCTIVE -> palette.danger
        rank == ButtonRank.SECONDARY -> Color.Transparent
        else -> palette.control
    }
    val contentColor: Color = when {
        !enabled -> palette.textDisabled
        rank == ButtonRank.PRIMARY -> palette.accentInk
        rank == ButtonRank.DESTRUCTIVE -> palette.dangerInk
        else -> palette.textPrimary
    }
    val borderColor: Color = when {
        !enabled -> palette.border
        rank == ButtonRank.PRIMARY -> palette.accent
        rank == ButtonRank.DESTRUCTIVE -> palette.danger
        isSelected -> palette.accent
        else -> palette.border
    }

    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        shape = shape,
        border = BorderStroke(metrics.borderWidth, borderColor),
        colors = ButtonDefaults.outlinedButtonColors(
            containerColor = containerColor,
            contentColor = contentColor,
            disabledContainerColor = palette.surfaceSunken,
            disabledContentColor = palette.textDisabled,
        ),
        contentPadding = PaddingValues(horizontal = metrics.horizontalPadding, vertical = metrics.glyphGap),
        modifier = modifier
            .defaultMinSize(minHeight = metrics.minTouchHeight)
            .semantics {
                role = Role.Button
                if (behavior == ButtonBehavior.TOGGLE || behavior == ButtonBehavior.EXCLUSIVE_CHOICE) {
                    selected = isSelected
                }
            },
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(metrics.glyphGap),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    modifier = Modifier.size(metrics.glyphSize),
                )
            }
            Text(text = label)
        }
    }
}
