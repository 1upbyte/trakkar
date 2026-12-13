package com.oneupbyte.trakkar

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import com.oneupbyte.trakkar.live.LiveTrackingBridge
import com.oneupbyte.trakkar.live.LiveTrackingController
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        LiveTrackingBridge.install(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, "com.oneupbyte.trakkar/battery-saver")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    val power = getSystemService(POWER_SERVICE) as PowerManager
                    LiveTrackingController.onBatterySaver = { events.success(it) }
                    events.success(power.isPowerSaveMode)
                }

                override fun onCancel(arguments: Any?) {
                    LiveTrackingController.onBatterySaver = null
                }
            })
        MethodChannel(
            messenger,
            "com.oneupbyte.trakkar/diagnostics",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "cacheDirectory" -> {
                        LocalDiagnostics.clean(applicationContext)
                        result.success(LocalDiagnostics.directory(applicationContext).path)
                    }
                    "nativeReport" -> result.success(LocalDiagnostics.report(applicationContext))
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("diagnostics_unavailable", "Could not read local diagnostics", null)
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.oneupbyte.trakkar/tracking-support",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getTrackingHealth" -> result.success(trackingHealth())
                "openLocationSettings" -> {
                    openAppSettings()
                    result.success(null)
                }
                "openBatterySettings" -> {
                    openBatterySettings()
                    result.success(null)
                }
                "requestAlwaysIfNeeded" -> result.success(null)
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        LiveTrackingController.onBatterySaver = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun trackingHealth(): Map<String, Boolean> {
        val foregroundGranted =
            checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED ||
                checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
        val backgroundGranted = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
        val activityRecognitionGranted = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION) ==
                PackageManager.PERMISSION_GRANTED
        val batteryRelevant = Build.VERSION.SDK_INT >= Build.VERSION_CODES.M
        val batteryOkay = !batteryRelevant ||
            (getSystemService(POWER_SERVICE) as PowerManager)
                .isIgnoringBatteryOptimizations(packageName)

        return mapOf(
            "locationAlways" to (foregroundGranted && backgroundGranted),
            "activityRecognitionOkay" to activityRecognitionGranted,
            "batteryOptimizationOkay" to batteryOkay,
            "batteryOptimizationRelevant" to batteryRelevant,
        )
    }

    private fun openAppSettings() {
        startActivity(
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName"),
            ),
        )
    }

    private fun openBatterySettings() {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
        } else {
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName"),
            )
        }
        try {
            startActivity(intent)
        } catch (_: Exception) {
            openAppSettings()
        }
    }
}
