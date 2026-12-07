package com.example.vigilancia_durazno

import android.annotation.SuppressLint
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.EventChannel

internal fun LocationManager.mapLocationProviders(): List<String> =
    listOf(LocationManager.GPS_PROVIDER, LocationManager.FUSED_PROVIDER, LocationManager.NETWORK_PROVIDER)
        .filter { it in allProviders }

internal class MapGpsUpdates(private val manager: LocationManager) :
    EventChannel.StreamHandler, LocationListener {
    private var sink: EventChannel.EventSink? = null
    private var lastFix: Location? = null

    @SuppressLint("MissingPermission")
    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val providers = manager.mapLocationProviders()
        if (providers.isEmpty()) {
            events.error("gps_unavailable", null, null)
            events.endOfStream()
            return
        }
        sink = events
        try {
            for (provider in providers) {
                manager.requestLocationUpdates(provider, 1000L, 0f, this, Looper.getMainLooper())
            }
            val recent = providers
                .filter { manager.isProviderEnabled(it) }
                .mapNotNull { manager.getLastKnownLocation(it) }
                .filter { ageMs(it) <= 60_000 && it.hasAccuracy() && it.accuracy <= 150 }
                .maxByOrNull { it.elapsedRealtimeNanos }
            if (recent != null) emitFix(recent, cached = true)
        } catch (_: SecurityException) {
            onCancel(null)
            events.error("gps_permission", null, null)
            events.endOfStream()
        } catch (_: IllegalArgumentException) {
            onCancel(null)
            events.error("gps_unavailable", null, null)
            events.endOfStream()
        }
    }

    override fun onLocationChanged(location: Location) {
        if (ageMs(location) > 20_000) return
        val previous = lastFix
        if (previous != null) {
            if (location.elapsedRealtimeNanos < previous.elapsedRealtimeNanos) return
            if (ageMs(previous) < 10_000 && previous.hasAccuracy() && location.hasAccuracy() &&
                location.accuracy > previous.accuracy * 2
            ) return
        }
        emitFix(location, cached = false)
    }

    private fun ageMs(location: Location): Long =
        ((SystemClock.elapsedRealtimeNanos() - location.elapsedRealtimeNanos) / 1_000_000L)
            .coerceAtLeast(0)

    private fun emitFix(location: Location, cached: Boolean) {
        lastFix = location
        sink?.success(mapOf(
            "lat" to location.latitude,
            "lng" to location.longitude,
            "ageMs" to ageMs(location),
            "cached" to cached,
            "accuracy" to if (location.hasAccuracy()) location.accuracy.toDouble() else null,
        ))
    }

    override fun onProviderDisabled(provider: String) {
        if (manager.mapLocationProviders().none { manager.isProviderEnabled(it) }) {
            lastFix = null
            sink?.success(mapOf("status" to "disabled"))
        }
    }

    override fun onProviderEnabled(provider: String) {
        if (lastFix == null) sink?.success(mapOf("status" to "waiting"))
    }

    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit

    override fun onCancel(arguments: Any?) {
        sink = null
        lastFix = null
        manager.removeUpdates(this)
    }
}
