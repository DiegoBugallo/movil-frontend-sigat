package com.example.vigilancia_durazno

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterActivity() {
    private var offlineChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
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

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        offlineChannel?.setMethodCallHandler(null)
        offlineChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
