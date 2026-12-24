package ua.chaff.notebook

import android.os.Bundle
import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** `FLAG_SECURE`, set once at app level and never toggled per screen. */
class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE,
        )
        super.onCreate(savedInstanceState)
        // Hold the back callback from the first frame; see
        // setFrameworkHandlesBack below. Idempotent if a restored state already
        // registered it inside super.onCreate.
        super.setFrameworkHandlesBack(true)
    }

    /** Flutter holds the back callback on every screen, roots included. */
    override fun setFrameworkHandlesBack(frameworkHandlesBack: Boolean) {
        super.setFrameworkHandlesBack(true)
    }

    /**
     * Back on a root screen backgrounds the task; it never finishes the
     * activity.
     */
    override fun popSystemNavigator(): Boolean {
        if (!moveTaskToBack(true)) {
            rootBackChannel?.invokeMethod(RootBackBridge.STAYED_IN_FRONT, null)
        }
        return true
    }

    /** Set in [configureFlutterEngine]; null only before the engine exists. */
    private var rootBackChannel: MethodChannel? = null

    /** Every channel this application has, registered in one place. */
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        KeystoreBridge.register(messenger)
        AudioBridge.register(messenger)
        CameraBridge.register(flutterEngine, this)
        Permissions.register(messenger, this)
        StorageBridge.register(messenger, this)
        AudioPlaybackBridge.register(messenger)
        quickExitChannel = QuickExitBridge.register(messenger)
        rootBackChannel = RootBackBridge.register(messenger)
    }

    /**
     * The quick exit's raw input. Volume keys are forwarded with their action
     * and never consumed: `super` still runs, so the system's volume HUD
     * appears and volume itself keeps working.
     */
    private var quickExitChannel: MethodChannel? = null

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (QuickExitBridge.isWatched(event.keyCode)) {
            val channel = quickExitChannel
            if (channel != null) {
                channel.invokeMethod(
                    "onKey",
                    mapOf(
                        "keycode" to event.keyCode,
                        "action" to event.action,
                    ),
                )
            }
        }
        return super.dispatchKeyEvent(event)
    }

    /** The only place a permission answer can arrive. */
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        Permissions.onResult(requestCode, grantResults)
    }

    /**
     * Playback stops here, and this is a second mechanism rather than
     * redundancy.
     */
    override fun onPause() {
        super.onPause()
        AudioPlaybackBridge.stopNow()
    }

    /**
     * The abandon route: leaving the app with our permission dialog open
     * delivers no callback at all, so the stop is the last event that is
     * guaranteed to arrive.
     */
    override fun onStop() {
        super.onStop()
        Permissions.onHostStopped()
    }
}
