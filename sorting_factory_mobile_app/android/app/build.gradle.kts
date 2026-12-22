import java.util.Base64

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Decode `--dart-define` flags (e.g. `--dart-define=APP_SLOT=2`) so a second
// side-by-side installable APK (`app-release2.apk`) can be built with its own
// Android package ID and launcher name while keeping `flutter build apk` /
// `flutter run` unchanged by default.
val dartDefines: Map<String, String> = (project.findProperty("dart-defines") as? String)
    ?.split(",")
    ?.filter { it.isNotBlank() }
    ?.mapNotNull { encoded ->
        runCatching {
            val decoded = String(Base64.getDecoder().decode(encoded), Charsets.UTF_8)
            val idx = decoded.indexOf('=')
            if (idx > 0) decoded.substring(0, idx) to decoded.substring(idx + 1) else null
        }.getOrNull()
    }
    ?.toMap()
    ?: emptyMap()

val appSlot: String? = dartDefines["APP_SLOT"]
    ?.trim()
    ?.takeIf { it.isNotEmpty() && it != "1" }

android {
    namespace = "com.example.sorting_factory_mobile_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = if (appSlot == null) {
            "com.example.sorting_factory_mobile_app"
        } else {
            "com.example.sorting_factory_mobile_app.v$appSlot"
        }
        manifestPlaceholders["appLabel"] = if (appSlot == null) {
            "sorting_factory_mobile_app"
        } else {
            "sorting_factory_mobile_app $appSlot"
        }
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}
