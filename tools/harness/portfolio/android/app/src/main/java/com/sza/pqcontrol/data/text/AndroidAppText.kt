package com.sza.pqcontrol.data.text

import android.content.Context
import com.sza.pqcontrol.domain.text.AppText

/** Resolves [AppText] from the resources of the current device locale. */
class AndroidAppText(private val context: Context) : AppText {
    override fun get(id: Int, vararg args: Any): String =
        if (args.isEmpty()) context.getString(id) else context.getString(id, *args)
}
