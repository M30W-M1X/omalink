plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "io.github.m30w_m1x.omalink"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.m30w_m1x.omalink"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        multiDexEnabled = true
    }

    signingConfigs {
        create("release") {
            val storePath = System.getenv("OMALINK_KEYSTORE_PATH")
            if (!storePath.isNullOrBlank()) {
                storeFile = file(storePath)
                storePassword = System.getenv("OMALINK_KEYSTORE_PASSWORD") ?: ""
                keyAlias = System.getenv("OMALINK_KEY_ALIAS") ?: ""
                keyPassword = System.getenv("OMALINK_KEY_PASSWORD") ?: ""
            }
        }
    }

    buildTypes {
        release {
            val hasReleaseKeystore = !System.getenv("OMALINK_KEYSTORE_PATH").isNullOrBlank()
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
}
