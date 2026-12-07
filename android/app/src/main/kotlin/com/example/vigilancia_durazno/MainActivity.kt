package com.example.vigilancia_durazno

import android.Manifest
import android.content.pm.PackageManager
import android.location.LocationManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterActivity() {
    private var offlineChannel: MethodChannel? = null
    private var mapLocationChannel: MethodChannel? = null
    private var mapGpsChannel: EventChannel? = null
    private var mapGpsUpdates: MapGpsUpdates? = null
    private var locationPermissionResult: MethodChannel.Result? = null

    private companion object {
        const val MAP_LOCATION_PERMISSION_REQUEST = 4105
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        mapLocationChannel = MethodChannel(messenger, "sigat/map_location").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "requestForegroundLocation") {
                    requestForegroundLocation(result)
                } else {
                    result.notImplemented()
                }
            }
        }
        getSystemService(LocationManager::class.java)?.let { manager ->
            val updates = MapGpsUpdates(manager)
            mapGpsUpdates = updates
            mapGpsChannel = EventChannel(messenger, "sigat/map_gps_updates").also {
                it.setStreamHandler(updates)
            }
        }
        val offlineKey by lazy { androidOfflineKey(applicationContext) }
        offlineChannel = MethodChannel(
            messenger, "sigat/offline_key", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue(),
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                val create = call.arguments as? Boolean
                when {
                    call.method != "getOfflineKey" -> result.notImplemented()
                    create == null -> result.error("offline_key_invalid", null, null)
                    else -> {
                        val key = try {
                            offlineKey.get(create)
                        } catch (_: Exception) {
                            // Nunca se envían errores internos ni datos sensibles al canal.
                            result.error("offline_key_unavailable", null, null)
                            return@setMethodCallHandler
                        }
                        result.success(key)
                    }
                }
            }
        }
    }

    private fun hasPreciseLocationPermission(): Boolean =
        checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun locationStatus(): String {
        if (!hasPreciseLocationPermission()) {
            return if (checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
                "approximate"
            } else {
                "denied"
            }
        }

        val manager = getSystemService(LocationManager::class.java) ?: return "unavailable"
        val providers = manager.mapLocationProviders()
        if (providers.isEmpty()) return "unavailable"
        return if (providers.any { manager.isProviderEnabled(it) }) "available" else "disabled"
    }

    private fun requestForegroundLocation(result: MethodChannel.Result) {
        if (hasPreciseLocationPermission()) {
            result.success(locationStatus())
            return
        }
        if (locationPermissionResult != null) {
            result.error("location_request_pending", null, null)
            return
        }
        locationPermissionResult = result
        requestPermissions(
            arrayOf(
                Manifest.permission.ACCESS_COARSE_LOCATION,
                Manifest.permission.ACCESS_FINE_LOCATION,
            ),
            MAP_LOCATION_PERMISSION_REQUEST,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == MAP_LOCATION_PERMISSION_REQUEST) {
            val result = locationPermissionResult
            locationPermissionResult = null
            result?.success(locationStatus())
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        offlineChannel?.setMethodCallHandler(null)
        offlineChannel = null
        mapLocationChannel?.setMethodCallHandler(null)
        mapLocationChannel = null
        mapGpsChannel?.setStreamHandler(null)
        mapGpsChannel = null
        mapGpsUpdates?.onCancel(null)
        mapGpsUpdates = null
        locationPermissionResult?.error("location_request_cancelled", null, null)
        locationPermissionResult = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
