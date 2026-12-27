package com.sza.pqcontrol.domain.text

import androidx.annotation.StringRes

/**
 * The one seam for localized text in the domain layer: domain code names a string resource and the
 * caller supplies the lookup, so no Android Context reaches the domain and JVM tests stay pure.
 */
interface AppText {
    fun get(@StringRes id: Int, vararg args: Any): String
}
