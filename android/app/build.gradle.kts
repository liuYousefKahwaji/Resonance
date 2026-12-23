import java.util.Base64

plugins {
    id("com.android.application")
    id("com.chaquo.python")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

apply(from = rootProject.file("just_audio_effects/patch.gradle"))

val updateTest = (project.findProperty("dart-defines") as? String).orEmpty().split(",").any {
    runCatching { String(Base64.getDecoder().decode(it)) == "RESONANCE_UPDATE_TEST=true" }.getOrDefault(false)
}
val updateTestX64 = updateTest && System.getenv("RESONANCE_TEST_ABI") == "x86_64"
val ciSigning = System.getenv("RESONANCE_KEYSTORE_PATH")
if (System.getenv("RESONANCE_CI_SIGNING_REQUIRED") == "true" && ciSigning.isNullOrEmpty()) {
    error("CI must restore the exact existing Resonance signing keystore")
}

android {
    namespace = "com.example.resonance"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // Chaquopy 17.0.0 requires Java 17
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.example.resonance"
        if (updateTest) applicationIdSuffix = ".updatertest"
        buildConfigField("boolean", "RESONANCE_UPDATE_TEST", updateTest.toString())
        manifestPlaceholders["appLabel"] = if (updateTest) "Resonance Update Test" else "Resonance"
        // Chaquopy 17.0.0 requires minSdk >= 24
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        ndk {
            // Resonance's release helper targets arm64, which covers modern
            // Android devices and keeps Flutter, FFmpeg and Python single-ABI.
            abiFilters += listOf(if (updateTestX64) "x86_64" else "arm64-v8a")
        }

    }

    buildFeatures { buildConfig = true }
    externalNativeBuild { cmake { path = file("../../native/update_patch/CMakeLists.txt"); version = "3.22.1" } }
    if (!ciSigning.isNullOrEmpty()) {
        signingConfigs.create("releaseExisting") {
            storeFile = file(ciSigning)
            storePassword = System.getenv("RESONANCE_KEYSTORE_PASSWORD") ?: error("Missing signing password")
            keyAlias = System.getenv("RESONANCE_KEY_ALIAS") ?: error("Missing signing alias")
            keyPassword = System.getenv("RESONANCE_KEY_PASSWORD") ?: error("Missing key password")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (ciSigning.isNullOrEmpty()) "debug" else "releaseExisting")
        }
    }

    packaging {
        jniLibs {
            // yt-dlp launches QuickJS as a subprocess. Android's default
            // direct-from-APK native loading leaves no executable filesystem
            // path, so extract native libraries into nativeLibraryDir.
            useLegacyPackaging = true
            // Some prebuilt plugins publish every ABI and bypass abiFilters.
            // Resonance's release target is arm64, so discard unreachable
            // FFmpeg/Python binaries from the final package explicitly.
            excludes += setOf("**/armeabi-v7a/*.so", if (updateTestX64) "**/arm64-v8a/*.so" else "**/x86_64/*.so")
        }
    }
}

dependencies {
    implementation("androidx.media:media:1.7.0")
    testImplementation("junit:junit:4.13.2")
    testImplementation("androidx.media3:media3-common:1.4.1") // Match just_audio's processor pipeline.
}

// Chaquopy uses Python 3.12 in the APK and needs the same minor version on
// the build host. CI places it on PATH. Local SDK managers can supply its path
// through RESONANCE_BUILD_PYTHON.
chaquopy {
    defaultConfig {
        version = "3.12"
        providers.environmentVariable("RESONANCE_BUILD_PYTHON").orNull?.let { buildPython(it) }
        pip {
            install("yt-dlp==2026.12.12")
            install("yt-dlp-ejs==0.9.0")
            install("ytmusicapi==1.12.2")
        }
    }
}

flutter {
    source = "../.."
}
