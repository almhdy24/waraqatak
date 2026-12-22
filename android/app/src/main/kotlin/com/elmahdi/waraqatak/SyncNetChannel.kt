package com.elmahdi.waraqatak

import android.app.Activity
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address

/**
 * Device sync helpers (docs/ANDROID_SYNC_NOTES.md):
 * - discover: finds the PC's `_waraqatak._tcp` service with NsdManager. The
 *   Wi-Fi multicast lock is held only while discovery runs and is always
 *   released. Returns at most 3 private IPv4 "host:port" strings.
 * - netState: metered network, battery saver, Wi-Fi/Ethernet, connected.
 * - setSecure: FLAG_SECURE on the window while a pairing screen is shown.
 * - freeBytes: free space before the pre-migration database copy.
 * - abi: primary CPU ABI for the redacted diagnostics report.
 * Nothing here is logged; no addresses leave the device.
 */
class SyncNetChannel(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, NAME)
    private val main = Handler(Looper.getMainLooper())

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "discover" -> discover((call.argument<Int>("timeoutMs") ?: 2500).toLong(), result)
            "netState" -> result.success(netState())
            "freeBytes" -> result.success(freeBytes(call.argument<String>("path")))
            "abi" -> result.success(Build.SUPPORTED_ABIS.firstOrNull() ?: "")
            "setSecure" -> {
                val on = call.argument<Boolean>("on") == true
                main.post {
                    if (on) activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    else activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Free bytes on the volume holding [path] (null when unknown). */
    private fun freeBytes(path: String?): Long? = try {
        StatFs(path ?: activity.applicationContext.filesDir.path).availableBytes
    } catch (_: Exception) {
        null
    }

    private fun netState(): Map<String, Boolean> {
        val ctx = activity.applicationContext
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
        var connected = false
        var local = false
        var metered = true
        try {
            val n = cm?.activeNetwork
            val caps = if (n == null) null else cm.getNetworkCapabilities(n)
            connected = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
            local = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true ||
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true
            metered = cm?.isActiveNetworkMetered ?: true
        } catch (_: Exception) {
        }
        return mapOf(
            "connected" to connected,
            "local" to local,
            "metered" to metered,
            "powerSave" to (pm?.isPowerSaveMode == true),
        )
    }

    private fun discover(timeoutMs: Long, result: MethodChannel.Result) {
        val ctx = activity.applicationContext
        val nsd = ctx.getSystemService(Context.NSD_SERVICE) as? NsdManager
        if (nsd == null) {
            result.success(emptyList<String>())
            return
        }
        val wifi = ctx.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        val lock = try {
            wifi?.createMulticastLock("waraqatak-sync")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) {
            null
        }
        val found = LinkedHashSet<String>()
        val pending = ArrayDeque<NsdServiceInfo>()
        var resolving = false
        var finished = false

        fun resolveNext() {
            if (finished || resolving) return
            val next = pending.removeFirstOrNull() ?: return
            resolving = true
            @Suppress("DEPRECATION")
            try {
                nsd.resolveService(next, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, code: Int) {
                        main.post { resolving = false; resolveNext() }
                    }

                    override fun onServiceResolved(info: NsdServiceInfo) {
                        val addrs = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
                        val port = info.port
                        main.post {
                            for (a in addrs) {
                                if (a is Inet4Address && (a.isSiteLocalAddress) && found.size < 3) {
                                    found.add("${a.hostAddress}:$port")
                                }
                            }
                            resolving = false
                            resolveNext()
                        }
                    }
                })
            } catch (_: Exception) {
                resolving = false
            }
        }

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onServiceFound(info: NsdServiceInfo) {
                main.post {
                    if (pending.size < 8) pending.addLast(info)
                    resolveNext()
                }
            }
        }

        try {
            nsd.discoverServices(SERVICE, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: Exception) {
            try { lock?.release() } catch (_: Exception) {}
            result.success(emptyList<String>())
            return
        }
        main.postDelayed({
            finished = true
            try { nsd.stopServiceDiscovery(listener) } catch (_: Exception) {}
            try { if (lock?.isHeld == true) lock.release() } catch (_: Exception) {}
            result.success(found.toList())
        }, timeoutMs.coerceIn(500L, 10000L))
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    companion object {
        const val NAME = "com.elmahdi.waraqatak/sync_net"
        const val SERVICE = "_waraqatak._tcp."
    }
}
