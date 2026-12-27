package com.sza.pqcontrol.ui.text

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import com.sza.pqcontrol.data.text.AndroidAppText
import com.sza.pqcontrol.domain.text.AppText

/** [AppText] for composables that call domain projectors directly. */
@Composable
fun rememberAppText(): AppText {
    val context = LocalContext.current
    return remember(context) { AndroidAppText(context) }
}
