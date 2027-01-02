import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystorePropertiesFile = rootProject.file("keystore.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
val keystoreProperties = Properties().apply {
    if (hasReleaseKeystore) {
        keystorePropertiesFile.inputStream().use { load(it) }
    }
}

android {
    namespace = "com.boxime.ime"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    androidResources {
        noCompress += listOf("bxlex", "bxlm")
        // A starter scheme can be copied from a desktop Rime directory. Never ship its history.
        ignoreAssetsPatterns.addAll(
            listOf("*.userdb", "*.userdb.txt", "user.yaml", "installation.yaml", "sync", "AGENTS.md"),
        )
    }

    packaging {
        jniLibs {
            useLegacyPackaging = false
            // 仅保留 arm64-v8a；依赖 AAR 会带入其它 ABI 的 .so。
            excludes += listOf("lib/armeabi-v7a/**", "lib/x86/**", "lib/x86_64/**")
        }
    }

    defaultConfig {
        applicationId = "com.boxime.ime"
        minSdk = 26
        targetSdk = 36
        ndk { abiFilters += "arm64-v8a" }
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                logger.warn("Boxime: keystore.properties not found; release build falls back to the debug signing key.")
                signingConfigs.getByName("debug")
            }
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter { source = "../.." }

dependencies {
    testImplementation("junit:junit:4.13.2")
    implementation("androidx.documentfile:documentfile:1.0.1")
    implementation("com.google.mlkit:digital-ink-recognition:19.0.0")
    implementation("org.apache.commons:commons-compress:1.28.0")
    val sherpaAar = file("libs/sherpa-onnx-1.13.5-qnn.aar")
    if (sherpaAar.exists()) {
        implementation(files(sherpaAar))
    }
}
