import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin
    // Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Nothing here generates a keystore, ever — a release key minted by the build
// would be a key whose private half this repository once saw, which defeats the
// point of holding one.
val chaffKeystore = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

fun chaffSigning(prop: String, env: String): String? =
    chaffKeystore.getProperty(prop) ?: System.getenv(env)

// No APK without libsodium, for every ABI it ships. The .so is built from
// source by `tool/build_libsodium.sh` and gitignored, so a clean checkout has
// none.
val chaffNativeAbis = listOf("arm64-v8a", "x86_64")

if (gradle.startParameter.taskNames.any { task ->
        val t = task.lowercase()
        listOf("assemble", "bundle", "install", "package").any { t.contains(it) }
    }
) {
    val missing = chaffNativeAbis.filter { abi ->
        val so = file("src/main/jniLibs/$abi/libsodium.so")
        !so.isFile || so.length() == 0L
    }
    if (missing.isNotEmpty()) {
        throw GradleException(
            """
            |Chaff: libsodium.so is missing for ${missing.joinToString(", ")}.
            |
            |An APK without it installs and crashes at the first cryptographic
            |call, silently. It is built from source and never committed.
            |
            |Build it, then run again:
            |  ANDROID_NDK_HOME=<path to NDK> tool/build_libsodium.sh
            |Expected: android/app/src/main/jniLibs/<abi>/libsodium.so for
            |  ${chaffNativeAbis.joinToString(", ")}
            """.trimMargin()
        )
    }
}

android {
    namespace = "ua.chaff.notebook"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID
        // (https://developer.android.com/studio/build/application-id.html).
        applicationId = "ua.chaff.notebook"
        // You can update the following values to match your application needs.
        minSdk = 29   // Android 10; below this the app does not install
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // The APK carries arm64-v8a and x86_64 only, and this block is the only
    // thing that makes that true. Do not add a second mechanism beside it; two
    // controls where one works is an invitation to trust the wrong one.
    packaging {
        jniLibs {
            excludes += listOf("**/armeabi-v7a/**", "**/x86/**", "**/mips*/**")
        }
    }

    // AGP embeds a list of this app's dependencies in the APK, encrypted to a
    // Google public key, and it is the reason two identical builds were not
    // byte-identical.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    buildTypes {
        release {
            // Shrink on.
            isMinifyEnabled = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )

            // A release APK signed by the debug key is an APK whose update path
            // and identity are worthless, and a quiet fallback would ship it.
            val storeFilePath = chaffSigning("storeFile", "CHAFF_STORE_FILE")
            val storePassword = chaffSigning("storePassword", "CHAFF_STORE_PASSWORD")
            val keyAlias = chaffSigning("keyAlias", "CHAFF_KEY_ALIAS")
            val keyPassword = chaffSigning("keyPassword", "CHAFF_KEY_PASSWORD")

            if (storeFilePath != null && storePassword != null && keyAlias != null && keyPassword != null) {
                signingConfig = signingConfigs.create("chaffRelease") {
                    storeFile = file(storeFilePath)
                    this.storePassword = storePassword
                    this.keyAlias = keyAlias
                    this.keyPassword = keyPassword
                }
            } else if (gradle.startParameter.taskNames.any {
                    it.lowercase().contains("release")
                }
            ) {
                throw GradleException(
                    """
                    |Chaff: no release signing material.
                    |
                    |A release build must be signed with the owner's key — it is
                    |deliberately not in this repository and no build may create one.
                    |
                    |Provide it either way below and run again:
                    |  * android/key.properties (gitignored):
                    |      storeFile=<path to keystore>
                    |      storePassword=...
                    |      keyAlias=...
                    |      keyPassword=...
                    |  * or the environment:
                    |      CHAFF_STORE_FILE / CHAFF_STORE_PASSWORD /
                    |      CHAFF_KEY_ALIAS / CHAFF_KEY_PASSWORD
                    """.trimMargin()
                )
            }
            // With no material and no release task requested (IDE sync, unit
            // tests, debug builds) the config stays unsigned and unused —
            // nothing below reads `release.signingConfig` speculatively.
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// CameraX, and nothing else.
dependencies {
    // 1.4.2 and not 1.3.4, and the reason is a shipping blocker rather than a
    // feature. 1.3.4 ships `libimage_processing_util_jni.so` with a 4 KB LOAD
    // alignment.
    val cameraX = "1.4.2"
    implementation("androidx.camera:camera-core:$cameraX")
    implementation("androidx.camera:camera-camera2:$cameraX")
    implementation("androidx.camera:camera-lifecycle:$cameraX")
}
