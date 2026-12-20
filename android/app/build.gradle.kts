import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

// Stored in the signed APK, so update selection never infers the scanner from
// installed libraries (both scanner plugins are linked into these builds).
val updateDefines: Map<String, String> = (project.findProperty("dart-defines") as? String)
    ?.split(",")?.associate {
        val pair = String(Base64.getDecoder().decode(it)).split("=", limit = 2)
        pair[0] to pair.getOrElse(1) { "" }
    } ?: emptyMap()
val updateScanner = updateDefines["UPDATE_SCANNER"] ?: "fdroid"
require(updateScanner in setOf("fdroid", "mlkit")) { "Invalid UPDATE_SCANNER" }
val updatePackaging = if (project.findProperty("split-per-abi") == "true") "split" else "universal"
val scrollAbis = (project.findProperty("target-platform") as? String)
    ?.split(",")
    ?.map {
        when (it) {
            "android-arm" -> "armeabi-v7a"
            "android-arm64" -> "arm64-v8a"
            "android-x64" -> "x86_64"
            else -> error("Unsupported Flutter target: $it")
        }
    }


android {
    namespace = "com.github.futpib.iroh_ssh_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        aidl = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "io.github.luxhypnomaster.scroll"
        if (project.findProperty("split-per-abi") != "true") {
            ndk.abiFilters.addAll(scrollAbis ?: listOf("arm64-v8a", "armeabi-v7a", "x86_64"))
        }
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["updateScanner"] = updateScanner
        manifestPlaceholders["updatePackaging"] = updatePackaging
        manifestPlaceholders["updateBaseCode"] = flutter.versionCode.toString()
    }

    signingConfigs {
        val keystorePath = System.getenv("SCROLL_KEYSTORE_PATH")
        if (!keystorePath.isNullOrBlank()) {
            create("release") {
                storeFile = file(keystorePath)
                storeType = "PKCS12"
                val password = requireNotNull(System.getenv("SCROLL_KEYSTORE_PASSWORD"))
                storePassword = password
                keyAlias = "scroll"
                keyPassword = password
            }
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
        }
        release {
            signingConfig = if (signingConfigs.names.contains("release")) {
                signingConfigs.getByName("release")
            } else {
                null
            }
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
