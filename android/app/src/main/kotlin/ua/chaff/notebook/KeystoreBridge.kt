package ua.chaff.notebook

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory

/**
 * The whole of Chaff's Kotlin surface for keys, and deliberately nothing else.
 */
object KeystoreBridge {
    const val CHANNEL = "ua.chaff.notebook/keystore"

    /** — the occupancy structures. */
    const val DEVICE_KEY = "chaff.device"

    /** — hardware binding. A burn never touches it; see [burn]. */
    const val HARDWARE_KEY = "chaff.hardware"

    /** — the burn class key. The only one a burn replaces. */
    const val BURN_KEY = "chaff.burn"

    /** The complete alias set, and it is an invariant rather than a list. */
    val ALIASES = listOf(DEVICE_KEY, HARDWARE_KEY, BURN_KEY)

    private const val STORE = "AndroidKeyStore"

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "ensureKeys" -> result.success(ensureKeys())
                    "aliases" -> result.success(presentAliases())
                    "hmac" -> {
                        val alias = call.argument<String>("alias")!!
                        val data = call.argument<ByteArray>("data")!!
                        result.success(hmac(alias, data))
                    }
                    "burn" -> {
                        burn()
                        result.success(null)
                    }
                    "replaceKey" -> {
                        replaceKey(call.argument<String>("alias")!!)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                // One error code for every cause.
                result.error("keystore", null, null)
            }
        }
    }

    private fun store(): KeyStore = KeyStore.getInstance(STORE).apply { load(null) }

    /** Creates every missing alias. Idempotent, silent, and unconditional. */
    fun ensureKeys(): Map<String, String> {
        val keyStore = store()
        val backing = HashMap<String, String>()
        for (alias in ALIASES) {
            if (!keyStore.containsAlias(alias)) generate(alias)
            backing[alias] = backingOf(store(), alias)
        }
        return backing
    }

    private fun presentAliases(): List<String> =
        store().aliases().toList().sorted()

    /** — never assume StrongBox. */
    private fun generate(alias: String) {
        try {
            generateWith(alias, strongBox = true)
        } catch (_: StrongBoxUnavailableException) {
            generateWith(alias, strongBox = false)
        }
    }

    private fun generateWith(alias: String, strongBox: Boolean) {
        val builder = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
            .setDigests(KeyProperties.DIGEST_SHA256)
        if (strongBox) builder.setIsStrongBoxBacked(true)
        KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_HMAC_SHA256, STORE)
            .apply { init(builder.build()) }
            .generateKey()
    }

    /**
     * Where the key actually lives, asked of the platform rather than guessed.
     */
    private fun backingOf(keyStore: KeyStore, alias: String): String {
        val key = keyStore.getKey(alias, null) as? SecretKey ?: return "absent"
        val info = SecretKeyFactory
            .getInstance(key.algorithm, STORE)
            .getKeySpec(key, KeyInfo::class.java) as KeyInfo

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return when (info.securityLevel) {
                KeyProperties.SECURITY_LEVEL_STRONGBOX -> "strongbox"
                KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> "hardware"
                KeyProperties.SECURITY_LEVEL_SOFTWARE -> "software"
                else -> "hardware"
            }
        }
        @Suppress("DEPRECATION")
        return if (info.isInsideSecureHardware) "hardware" else "software"
    }

    /** `HMAC-SHA-256(key(alias), data)`. */
    fun hmac(alias: String, data: ByteArray): ByteArray {
        val key = store().getKey(alias, null) as SecretKey
        return Mac.getInstance("HmacSHA256").apply { init(key) }.doFinal(data)
    }

    /** — delete [BURN_KEY] and regenerate it under the same alias. */
    fun burn() = replaceKey(BURN_KEY)

    /** Deletes one key and generates another under the same alias. */
    private fun replaceKey(alias: String) {
        require(alias in ALIASES)
        store().deleteEntry(alias)
        generate(alias)
    }
}
