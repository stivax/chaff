package ua.chaff.notebook

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The two runtime permissions Chaff holds, and nothing that asks for them on
 * its own initiative.
 */
object Permissions {
    private const val CHANNEL = "ua.chaff.notebook/permissions"
    private const val REQUEST_CODE = 0x0C4A

    /**
     * How long a request may sit unanswered before it is resolved as not
     * granted.
     */
    private const val PENDING_TIMEOUT_MS = 120_000L

    private val mainHandler = Handler(Looper.getMainLooper())

    private val supported = mapOf(
        "camera" to Manifest.permission.CAMERA,
        "microphone" to Manifest.permission.RECORD_AUDIO,
    )

    private var pending: MethodChannel.Result? = null

    /** The leave-it-open route: resolve, and clear the guard with it. */
    private val expirePending = Runnable { resolve(false) }

    fun register(messenger: BinaryMessenger, activity: Activity) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            val name = supported[call.argument<String>("name")]
            if (name == null) {
                // An unknown name is not a distinguishable failure; it is
                // simply not granted.
                result.success(false)
                return@setMethodCallHandler
            }
            when (call.method) {
                "check" -> result.success(granted(activity, name))

                "request" -> {
                    if (granted(activity, name)) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    // One request in flight at a time. A second is answered
                    // "not granted" rather than queued: the user is looking at
                    // a dialog, and two dialogs is a worse answer than one.
                    if (pending != null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    pending = result
                    mainHandler.postDelayed(expirePending, PENDING_TIMEOUT_MS)
                    ActivityCompat.requestPermissions(
                        activity,
                        arrayOf(name),
                        REQUEST_CODE,
                    )
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun granted(activity: Activity, permission: String): Boolean =
        ContextCompat.checkSelfPermission(activity, permission) ==
            PackageManager.PERMISSION_GRANTED

    /** Forwarded from [MainActivity]; there is nowhere else it can arrive. */
    fun onResult(requestCode: Int, results: IntArray) {
        if (requestCode != REQUEST_CODE) return
        resolve(
            results.isNotEmpty() && results[0] == PackageManager.PERMISSION_GRANTED,
        )
    }

    /**
     * Forwarded from [MainActivity.onStop]: the host was fully covered while
     * our dialog was open — the abandon route.
     */
    fun onHostStopped() {
        resolve(false)
    }

    /** The one exit for every route; also clears the deadline. */
    private fun resolve(granted: Boolean) {
        mainHandler.removeCallbacks(expirePending)
        val answer = pending
        pending = null
        answer?.success(granted)
    }
}
