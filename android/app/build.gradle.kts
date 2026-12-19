import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

val envKeystorePath = System.getenv("KEYSTORE_PATH")
val envKeystorePassword = System.getenv("KEYSTORE_PASSWORD")
val envKeyAlias = System.getenv("KEY_ALIAS")
val envKeyPassword = System.getenv("KEY_PASSWORD")

val useEnvSigning = !envKeystorePath.isNullOrBlank() &&
    !envKeystorePassword.isNullOrBlank() &&
    !envKeyAlias.isNullOrBlank() &&
    !envKeyPassword.isNullOrBlank()

val propStoreFile = keystoreProperties.getProperty("storeFile")
val propStorePassword = keystoreProperties.getProperty("storePassword")
val propKeyAlias = keystoreProperties.getProperty("keyAlias")
val propKeyPassword = keystoreProperties.getProperty("keyPassword")

val usePropertiesSigning = keystorePropertiesFile.exists() &&
    !propStoreFile.isNullOrBlank() &&
    !propStorePassword.isNullOrBlank() &&
    !propKeyAlias.isNullOrBlank() &&
    !propKeyPassword.isNullOrBlank()

val hasReleaseSigning = useEnvSigning || usePropertiesSigning
val requireReleaseSigning =
    (project.findProperty("requireReleaseSigning") as? String)?.toBoolean() == true

if (requireReleaseSigning && !hasReleaseSigning) {
    throw GradleException(
        "Release signing is required (-PrequireReleaseSigning=true), but keystore " +
            "env vars or android/key.properties are missing or incomplete."
    )
}

android {
    namespace = "com.viewdex.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        applicationId = "com.viewdex.app"
        minSdk = 24
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                if (useEnvSigning) {
                    storeFile = file(envKeystorePath!!)
                    storePassword = envKeystorePassword
                    keyAlias = envKeyAlias
                    keyPassword = envKeyPassword
                } else {
                    storeFile = file(propStoreFile!!)
                    storePassword = propStorePassword
                    keyAlias = propKeyAlias
                    keyPassword = propKeyPassword
                }
            }
        }
    }

    buildTypes {
        release {
            // Use the release keystore when configured (key.properties or CI env vars),
            // otherwise fall back to debug signing for local/contributor test builds.
            signingConfig = if (hasReleaseSigning) {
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
