package ua.chaff.notebook

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The one thing Dart must hear about a root Back: Android refused to move the
 * task behind.
 */
object RootBackBridge {
    private const val CHANNEL = "ua.chaff.notebook/rootback"

    /** Sent with no arguments when `moveTaskToBack(true)` returned `false`. */
    const val STAYED_IN_FRONT = "stayedInFront"

    fun register(messenger: BinaryMessenger): MethodChannel =
        MethodChannel(messenger, CHANNEL)
}
