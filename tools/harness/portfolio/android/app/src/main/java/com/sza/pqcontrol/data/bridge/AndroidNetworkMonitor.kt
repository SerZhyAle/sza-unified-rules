package com.sza.pqcontrol.data.bridge

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.provider.Settings
import com.sza.pqcontrol.domain.model.NetworkEnvironment
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

interface NetworkEnvironmentProvider {
    val environment: StateFlow<NetworkEnvironment>
    fun currentEnvironment(): NetworkEnvironment
    fun start()
    fun stop()
}

/**
 * Monitors Wi-Fi, cellular, offline, and airplane-mode transitions using API 24+ callbacks.
 */
class AndroidNetworkMonitor(
    private val context: Context,
) : NetworkEnvironmentProvider {
    private val connectivityManager =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val _environment = MutableStateFlow(readEnvironment())
    override val environment: StateFlow<NetworkEnvironment> = _environment.asStateFlow()

    private var callback: ConnectivityManager.NetworkCallback? = null

    override fun currentEnvironment(): NetworkEnvironment {
        val env = readEnvironment()
        _environment.value = env
        return env
    }

    override fun start() {
        if (callback != null) return
        val nextCallback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                _environment.value = readEnvironment()
            }

            override fun onLost(network: Network) {
                _environment.value = readEnvironment()
            }

            override fun onCapabilitiesChanged(
                network: Network,
                networkCapabilities: NetworkCapabilities,
            ) {
                _environment.value = readEnvironment()
            }
        }
        callback = nextCallback
        runCatching {
            connectivityManager.registerDefaultNetworkCallback(nextCallback)
        }.onFailure {
            callback = null
        }
        _environment.value = readEnvironment()
    }

    override fun stop() {
        val existing = callback ?: return
        callback = null
        runCatching {
            connectivityManager.unregisterNetworkCallback(existing)
        }
    }

    private fun readEnvironment(): NetworkEnvironment {
        val airplaneOn = runCatching {
            Settings.Global.getInt(context.contentResolver, Settings.Global.AIRPLANE_MODE_ON, 0) != 0
        }.getOrDefault(false)
        if (airplaneOn) return NetworkEnvironment.AIRPLANE_MODE

        val active = connectivityManager.activeNetwork ?: return NetworkEnvironment.OFFLINE
        val caps = connectivityManager.getNetworkCapabilities(active) ?: return NetworkEnvironment.OFFLINE
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> NetworkEnvironment.WIFI

            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> NetworkEnvironment.CELLULAR
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) -> NetworkEnvironment.UNKNOWN
            else -> NetworkEnvironment.OFFLINE
        }
    }
}
