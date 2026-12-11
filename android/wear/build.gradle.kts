import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Same keystore file as the phone (`android/key.properties`, untracked). The
// Data Layer only pairs a watch app with a phone app that has the same
// application id AND the same signing certificate, so a watch release signed with
// anything else installs fine and then never hears from the phone. The file is
// optional, as for `:app`: a debug build and a clone without it still configure,
// and a release build is refused at packaging time unless `-PallowDebugSigning`.
// `:app/build.gradle.kts` owns the original; keep the two in step.
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
val allowDebugSigning =
    providers.gradleProperty("allowDebugSigning").map { it != "false" }.getOrElse(false)
val keystoreProperties =
    Properties().apply {
        if (hasReleaseKeystore) {
            keystorePropertiesFile.inputStream().use { load(it) }
        }
    }

fun keystoreProperty(name: String): String =
    keystoreProperties.getProperty(name)?.takeIf { it.isNotBlank() }
        ?: throw GradleException(
            "android/key.properties is present but has no `$name`. " +
                "Fill it in (see android/key.properties.example) or delete the " +
                "file to fall back to debug signing.",
        )

android {
    // The namespace is the Kotlin package and the R class; it stays `.wear` so the
    // two modules' generated classes do not collide. Only the application id below
    // is shared with the phone, on purpose (see android/wear/README.md).
    namespace = "ai.augustyniak.capture.wear"
    compileSdk = 36

    defaultConfig {
        applicationId = "ai.augustyniak.capture"
        minSdk = 30
        targetSdk = 35
        // Explicit and independent of the phone's Flutter-derived code: the two
        // APKs never meet on one device. Raise it by one per watch release.
        versionCode = 2
        versionName = "0.1.0"
    }

    // Pure-Kotlin code shared with the other Android module (DurableFile, WireFormat):
    // one source dir, compiled into both, so the two ends cannot drift apart.
    sourceSets {
        getByName("main").java.srcDir("../shared/src/main/kotlin")
        getByName("test").java.srcDir("../shared/src/test/kotlin")
    }

    buildFeatures {
        compose = true
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperty("keyAlias")
                keyPassword = keystoreProperty("keyPassword")
                storePassword = keystoreProperty("storePassword")
                storeFile =
                    keystoreProperty("storeFile").let { path ->
                        val candidate = File(path)
                        if (candidate.isAbsolute) candidate else rootProject.file(path)
                    }.also {
                        if (!it.exists()) {
                            throw GradleException(
                                "Keystore not found at ${it.absolutePath} " +
                                    "(storeFile in android/key.properties).",
                            )
                        }
                    }
            }
        }
    }

    buildTypes {
        release {
            signingConfig =
                signingConfigs.getByName(if (hasReleaseKeystore) "release" else "debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

// A release APK signed with the debug key would install and then never pair with
// the phone, so without key.properties every release packaging task (APK and
// bundle) stops here unless `-PallowDebugSigning` says the debug key is intended.
tasks.matching { it.name in setOf("validateSigningRelease", "packageRelease", "bundleRelease") }
    .configureEach {
        outputs.upToDateWhen { false }
        doFirst {
            if (!hasReleaseKeystore && !allowDebugSigning) {
                throw GradleException(
                    "Release build without android/key.properties would be signed " +
                        "with the debug key, and a watch signed differently from the " +
                        "phone never pairs. Add key.properties (see " +
                        "key.properties.example) or pass -PallowDebugSigning.",
                )
            }
        }
    }

// Wear Compose 1.7 needs compileSdk 37 and AGP 9.1; the project pins AGP 8.x
// (docs/platform-setup.md), so these stay on the 1.6 line until that pin moves.
dependencies {
    implementation("androidx.activity:activity-compose:1.12.4")
    implementation("androidx.wear.compose:compose-material3:1.6.2")
    implementation("androidx.wear.compose:compose-foundation:1.6.2")
    implementation("androidx.wear.compose:compose-navigation:1.6.2")
    implementation("androidx.wear.tiles:tiles:1.6.2")
    implementation("androidx.wear.protolayout:protolayout:1.4.2")
    implementation("androidx.concurrent:concurrent-futures:1.3.0")
    implementation("androidx.wear.watchface:watchface-complications-data-source-ktx:1.3.0")
    implementation("com.google.android.gms:play-services-wearable:19.0.0")
    // play-services-wearable drags in fragment 1.1.0, which lint rejects next to the
    // activity-result API WearActivity uses for the microphone permission.
    implementation("androidx.fragment:fragment:1.8.9")
    implementation("androidx.work:work-runtime-ktx:2.10.2")
    testImplementation("junit:junit:4.13.2")
}
