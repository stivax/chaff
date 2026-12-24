package ua.chaff.notebook

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Answers one question: where this application's internal storage is. */
object StorageBridge {
    private const val CHANNEL = "ua.chaff.notebook/storage"

    fun register(messenger: BinaryMessenger, context: Context) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "containerDir" -> result.success(context.filesDir.absolutePath)
                else -> result.notImplemented()
            }
        }
    }
}
