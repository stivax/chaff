package ua.chaff.notebook

import android.view.KeyEvent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Volume-key events, forwarded so the quick exit can be keyed on hardware that
 * exists on every phone.
 */
object QuickExitBridge {
    private const val CHANNEL = "ua.chaff.notebook/quickexit"

    /** Volume keys only; every other code is not this bridge's business. */
    fun isWatched(keyCode: Int): Boolean =
        keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN

    fun register(messenger: BinaryMessenger): MethodChannel =
        MethodChannel(messenger, CHANNEL)
}
