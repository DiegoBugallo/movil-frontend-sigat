package com.example.vigilancia_durazno

import android.Manifest
import android.content.pm.PackageManager
import android.location.LocationManager
import androidx.core.location.LocationManagerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterActivity() {
    private var offlineChannel: MethodChannel? = null
    private var mapLocationChannel: MethodChannel? = null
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

    private fun hasLocationPermission(): Boolean =
        checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun locationStatus(): String {
        if (!hasLocationPermission()) return "denied"
        val manager = getSystemService(LocationManager::class.java)
        return if (manager != null && LocationManagerCompat.isLocationEnabled(manager)) {
            "available"
        } else {
            "disabled"
        }
    }

    private fun requestForegroundLocation(result: MethodChannel.Result) {
        if (hasLocationPermission()) {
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
        locationPermissionResult?.error("location_request_cancelled", null, null)
        locationPermissionResult = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
