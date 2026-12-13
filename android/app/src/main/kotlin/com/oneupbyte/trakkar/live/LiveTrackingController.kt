package com.oneupbyte.trakkar.live

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import com.oneupbyte.trakkar.BuildConfig
import kotlinx.coroutines.*
import org.json.JSONObject
import org.traccar.client.*
import java.net.HttpURLConnection
import java.net.URI

/** Uses the running Traccar foreground service; never launches permission UI from a push. */
object LiveTrackingController {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var job: Job? = null
    private var generation = 0
    private var deadline = 0L
    private const val PREFS = "trakkar-live-tracking"

    // The provider runs once per tracking process, including launches without
    // an Activity. Flutter only listens for the Traccar-only fallback.
    var onBatterySaver: ((Boolean) -> Unit)? = null

    fun observeBatterySaver(context: Context) {
        val power = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        context.registerReceiver(object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                onBatterySaver?.invoke(power.isPowerSaveMode)
                val pending = goAsync()
                scope.launch {
                    try {
                        reportBatterySaver(context.applicationContext)
                    } finally {
                        pending.finish()
                    }
                }
            }
        }, IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED))
    }

    fun setReportingEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putBoolean("enabled", enabled).apply()
    }

    private suspend fun reportBatterySaver(context: Context) = withContext(Dispatchers.IO) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (!prefs.getBoolean("enabled", false)) return@withContext
        val endpoint = prefs.getString("endpoint", null) ?: return@withContext
        val token = prefs.getString("token", null) ?: return@withContext
        val power = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        val body = JSONObject().put("enabled", power.isPowerSaveMode)
            .put("observedAt", System.currentTimeMillis()).toString()
        try {
            val connection = URI("$endpoint/v1/battery-saver").toURL().openConnection() as HttpURLConnection
            try {
                connection.connectTimeout = 3000
                connection.readTimeout = 3000
                connection.instanceFollowRedirects = false
                connection.requestMethod = "PUT"
                connection.doOutput = true
                connection.setRequestProperty("Authorization", "Bearer $token")
                connection.setRequestProperty("Content-Type", "application/json")
                connection.outputStream.use { it.write(body.toByteArray()) }
                connection.responseCode
            } finally { connection.disconnect() }
        } catch (_: Exception) { /* Retry on the next device-session check. */ }
    }

    suspend fun configure(context: Context, arguments: Map<*, *>) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        // Cancel an older live job without restoring its connection/profile.
        // Android configuration is owned here, including ordinary SDK setup.
        prefs.edit().putBoolean("temporary", false).commit()
        pause(context)
        val next = JSONObject(arguments)
        val previous = prefs.getString("baseline", null)?.let { JSONObject(it) }
        if (previous != null && (previous.optString("deviceId") != next.optString("deviceId") ||
                previous.optString("serverUrl") != next.optString("serverUrl"))) {
            prefs.edit().clear().commit()
        }
        prefs.edit().putString("baseline", next.toString()).commit()
        baseline(context)?.let { TrackingProfile.apply(context, it) }
    }

    fun register(context: Context, endpoint: String, token: String) {
        require(URI(endpoint).scheme == "https")
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("endpoint", endpoint.trimEnd('/')).putString("token", token).apply()
    }

    fun reconcile(context: Context) {
        val epoch = generation
        scope.launch {
            if (epoch != generation) return@launch
            if (job?.isActive == true) return@launch
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            // A process killed during live mode must not retain that profile forever.
            if (prefs.getBoolean("temporary", false)) restore(context)
            val until = fetchDeadline(context) ?: return@launch
            if (epoch == generation && until > SystemClock.elapsedRealtime()) kick(context, until)
        }
    }

    private fun kick(context: Context, until: Long) {
        if (until <= SystemClock.elapsedRealtime()) {
            if (BuildConfig.DEBUG && BuildConfig.BUILD_TYPE == "debug") Log.w("TrakkarLive", "activation_rejected reason=expiry_out_of_range")
            return
        }
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.getString("token", null) == null) {
            if (BuildConfig.DEBUG && BuildConfig.BUILD_TYPE == "debug") Log.w("TrakkarLive", "activation_rejected reason=not_registered")
            return
        }
        deadline = maxOf(deadline, until)
        if (job?.isActive == true) return
        val epoch = ++generation
        job = scope.launch {
            try {
                val tracker = sharedTracker() ?: run {
                    if (BuildConfig.DEBUG && BuildConfig.BUILD_TYPE == "debug") Log.w("TrakkarLive", "activation_rejected reason=tracker_unavailable")
                    return@launch
                }
                // Do not restart tracking that the person has stopped.
                if (!tracker.state.value.enabled) {
                    if (BuildConfig.DEBUG && BuildConfig.BUILD_TYPE == "debug") Log.w("TrakkarLive", "activation_rejected reason=tracking_disabled")
                    return@launch
                }
                val base = baseline(context) ?: run {
                    if (BuildConfig.DEBUG && BuildConfig.BUILD_TYPE == "debug") Log.w("TrakkarLive", "activation_rejected reason=baseline_missing")
                    return@launch
                }
                prefs.edit().putBoolean("temporary", true).commit()
                TrackingProfile.apply(context, base.copy(location = base.location.copy(
                    accuracy = Accuracy.HIGH, distanceMeters = 0, intervalSeconds = 5,
                    angleDegrees = 0, stopDetection = false,
                )))
                LiveTrackingNotification.show(context, deadline - SystemClock.elapsedRealtime())
                if (BuildConfig.DEBUG && BuildConfig.BUILD_TYPE == "debug") Log.i("TrakkarLive", "live_profile_activated")
                while (isActive && epoch == generation && SystemClock.elapsedRealtime() < deadline) {
                    val remaining = deadline - SystemClock.elapsedRealtime()
                    delay(minOf(10000L, remaining).coerceAtLeast(1))
                    // Failures do not extend the old lease. Server cancellation shortens it.
                    fetchDeadline(context)?.let { deadline = it }
                    val nextRemaining = deadline - SystemClock.elapsedRealtime()
                    if (nextRemaining > 0) LiveTrackingNotification.show(context, nextRemaining)
                }
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                if (BuildConfig.DEBUG && BuildConfig.BUILD_TYPE == "debug") Log.w("TrakkarLive", "live_profile_failed")
            } finally {
                if (epoch == generation) withContext(NonCancellable) { restore(context) }
            }
        }
    }

    suspend fun pause(context: Context) {
        generation++
        job?.cancelAndJoin()
        job = null
        restore(context)
    }

    suspend fun clear(context: Context) {
        pause(context)
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().commit()
    }

    private suspend fun restore(context: Context) {
        LiveTrackingNotification.hide(context)
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (!prefs.getBoolean("temporary", false)) return
        val base = baseline(context) ?: return
        try {
            TrackingProfile.apply(context, base)
            prefs.edit().putBoolean("temporary", false).commit()
            if (BuildConfig.DEBUG && BuildConfig.BUILD_TYPE == "debug") Log.i("TrakkarLive", "baseline_restored")
        } catch (_: Exception) { /* retry on next process launch */ }
        deadline = 0
    }

    private fun baseline(context: Context): Config? {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("baseline", null) ?: return null
        val data = JSONObject(raw)
        return Config(serverUrl = data.getString("serverUrl"), deviceId = data.getString("deviceId"),
            // MEDIUM uses network location; live mode copies this config with
            // HIGH to use GPS. Restoring the baseline releases the GPS request.
            preferPlatformProviders = true,
            // A positive distance makes the SDK discard intervalSeconds.
            location = LocationConfig(accuracy = Accuracy.MEDIUM, distanceMeters = 0, intervalSeconds = 600, stopTimeoutSeconds = 120),
            buffer = true, notification = NotificationConfig(text = "Trakkar is sharing your location"))
    }

    private suspend fun fetchDeadline(context: Context): Long? = withContext(Dispatchers.IO) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val endpoint = prefs.getString("endpoint", null) ?: return@withContext null
        val token = prefs.getString("token", null) ?: return@withContext null
        try {
            val connection = URI("$endpoint/v1/device-session").toURL().openConnection() as HttpURLConnection
            try {
                connection.connectTimeout = 3000
                connection.readTimeout = 3000
                connection.instanceFollowRedirects = false
                connection.setRequestProperty("Authorization", "Bearer $token")
                if (connection.responseCode != 200) return@withContext 0L
                val value = JSONObject(connection.inputStream.bufferedReader().use { it.readText() })
                val saved = value.optJSONObject("batterySaver")
                val power = context.getSystemService(Context.POWER_SERVICE) as PowerManager
                if (saved != null && saved.opt("enabled") != power.isPowerSaveMode) {
                    scope.launch { reportBatterySaver(context) }
                }
                LiveTrackingLease.deadline(
                    value.getLong("expiresAt"), value.getLong("serverTime"), SystemClock.elapsedRealtime(),
                )
            } finally { connection.disconnect() }
        } catch (_: Exception) { null }
    }
}
