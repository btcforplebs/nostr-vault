import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
    id("com.google.dagger.hilt.android")
    id("com.google.devtools.ksp")
}

val localProps = Properties().apply {
    val f = rootProject.file("local.properties")
    if (f.exists()) load(f.inputStream())
}

// nostr.build GIF key from the gitignored local.properties (see defaultConfig).
val gifKey = (localProps["NOSTR_BUILD_GIF_KEY"] as String?)?.trim().orEmpty()
// Podcast Index key + secret (boost note Play row, show GUID lookup on tap), also from local.properties.
// Optional: without them the lookup is skipped (PodcastIndexClient.isConfigured).
val podcastIndexKey = (localProps["PODCAST_INDEX_KEY"] as String?)?.trim().orEmpty()
val podcastIndexSecret = (localProps["PODCAST_INDEX_SECRET"] as String?)?.trim().orEmpty()

// Release gate: a release build without the GIF key would ship with the GIF button hidden, which has happened from
// fresh checkouts more than once. Fails at execution, not configuration, so debug builds and tests never need the key.
val checkGifKey = tasks.register("checkGifKey") {
    val missing = gifKey.isEmpty()
    doLast {
        if (missing) throw GradleException(
            "NOSTR_BUILD_GIF_KEY is missing from local.properties, so this release would hide the GIF button. " +
                "Copy it from the main checkout's NostrVault/local.properties."
        )
    }
}
tasks.matching { it.name == "preReleaseBuild" }.configureEach { dependsOn(checkGifKey) }

android {
    namespace = "com.nostrvault"
    compileSdk = 37

    // Only wire the release signer when local.properties actually carries the
    // keystore. The unconditional `as String` casts here threw at configuration
    // time on any checkout without it, which failed even `compileDebugKotlin` —
    // a debug build has no business needing the release keystore.
    val hasReleaseKeystore = listOf(
        "KEYSTORE_PATH", "KEYSTORE_PASSWORD", "KEY_ALIAS", "KEY_PASSWORD",
    ).all { localProps[it] != null }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = file(localProps["KEYSTORE_PATH"] as String)
                storePassword = localProps["KEYSTORE_PASSWORD"] as String
                keyAlias = localProps["KEY_ALIAS"] as String
                keyPassword = localProps["KEY_PASSWORD"] as String
            }
        }
    }

    defaultConfig {
        applicationId = "com.nostrvault.app"
        minSdk = 26
        targetSdk = 36
        versionCode = 166
        versionName = "3.5.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        // nostr.build GIF API key. The repo is public, so it never goes in
        // git: it comes from the gitignored local.properties. Without it the
        // GIF button stays hidden (a picker that finds nothing must not ship).
        // A release build without it fails (checkGifKey, above the android block).
        buildConfigField("String", "NOSTR_BUILD_GIF_KEY", "\"$gifKey\"")
        buildConfigField("String", "PODCAST_INDEX_KEY", "\"$podcastIndexKey\"")
        buildConfigField("String", "PODCAST_INDEX_SECRET", "\"$podcastIndexSecret\"")

        vectorDrawables {
            useSupportLibrary = true
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            // Unsigned without a keystore; `assembleRelease` then produces an
            // unsigned APK instead of failing the whole configuration phase.
            if (hasReleaseKeystore) signingConfig = signingConfigs.getByName("release")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
        debug {
            isMinifyEnabled = false
            // applicationIdSuffix = ".debug"  // Commented out to allow debug builds to replace release builds
        }
    }

    // One APK per ABI instead of a universal one (both libs in one file would
    // add ~45 MB for everyone). arm64-v8a is the main download; armeabi-v7a is
    // for phones that run a 32-bit-only Android build, such as budget Galaxy
    // A0x/A1x models (b108 refused to install on one, 2026-11-20). x86_64
    // libhaven from `just android-build` stays out of release APKs.
    // Outputs: app-arm64-v8a-release.apk, app-armeabi-v7a-release.apk.
    splits {
        abi {
            isEnable = true
            reset()
            include("arm64-v8a", "armeabi-v7a")
            isUniversalApk = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // The share portal's JSON fixtures are shared with the Swift tests
    // (docs/SHARE_PORTAL_CONTRACT.md): one copy, read by both.
    sourceSets.getByName("test").resources.srcDir("../../HavenApp/MediaLogicTests/Tests/MediaLogicTests/Fixtures/SharePortal")
    // The list wipe alarm's cases, shared the same way (docs/LIST_WIPE_ALARM.md).
    sourceSets.getByName("test").resources.srcDir("../../HavenApp/MediaLogicTests/Tests/MediaLogicTests/Fixtures/ListAlarm")

    testOptions {
        unitTests {
            // android.util.Log throws "not mocked" by default, which fails any
            // JVM test that walks through code that logs — which is most of it.
            isReturnDefaultValues = true
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
        // org.fips.IFipsNode, the FIPS app's node service (vendored from upstream).
        aidl = true
    }

    // Translate post's language-ID model is already compressed; stored as is
    // it opens as a file descriptor (LanguageIdentifier compares its length).
    androidResources {
        noCompress += "ftz"
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
        // Keep the Go .so files
        jniLibs {
            keepDebugSymbols += "**/*.so"
        }
    }

    // Wire Go relay build as a pre-build step
    // Uncomment when NDK is installed and Go cross-compilation is configured
    // tasks.register<Exec>("buildGoRelay") {
    //     workingDir = rootDir
    //     commandLine("bash", "build_haven_android.sh")
    // }
    // tasks.named("preBuild") { dependsOn("buildGoRelay") }

    externalNativeBuild {
        cmake {
            path = file("src/main/CMakeLists.txt")
            version = "3.22.1"
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    // ---- Compose BOM ----
    val composeBom = platform("androidx.compose:compose-bom:2026.09.00")
    implementation(composeBom)
    androidTestImplementation(composeBom)

    // Compose UI
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.animation:animation")

    // Navigation
    implementation("androidx.navigation:navigation-compose:2.10.2")

    // Lifecycle + ViewModel
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.11.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.11.0")
    implementation("androidx.lifecycle:lifecycle-service:2.11.0")
    implementation("androidx.lifecycle:lifecycle-process:2.11.0")

    // Activity
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.core:core-ktx:1.19.1")

    // Fragment (FragmentActivity host) + Biometric (reveal-key auth)
    implementation("androidx.fragment:fragment-ktx:1.9.1")
    implementation("androidx.biometric:biometric:1.1.0")

    // ---- Dependency Injection (Hilt) ----
    implementation("com.google.dagger:hilt-android:2.60.1")
    ksp("com.google.dagger:hilt-android-compiler:2.60.1")
    implementation("androidx.hilt:hilt-lifecycle-viewmodel-compose:1.4.0")

    // ---- Networking ----
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    // In-app browser: a document-start script in every frame (WebViewCompat.addDocumentStartJavaScript).
    implementation("androidx.webkit:webkit:1.14.0")

    // ---- Image Loading (Coil) ----
    implementation("androidx.exifinterface:exifinterface:1.4.2")
    implementation("io.coil-kt:coil-compose:2.7.0")
    implementation("io.coil-kt:coil-gif:2.7.0")
    implementation("io.coil-kt:coil-video:2.7.0")

    // ---- Video (ExoPlayer / Media3) ----
    implementation("androidx.media3:media3-exoplayer:1.11.1")
    implementation("androidx.media3:media3-ui:1.11.1")
    // Live streams are HLS (.m3u8); ExoPlayer needs this to open one.
    implementation("androidx.media3:media3-exoplayer-hls:1.11.1")
    // Music: a MediaSessionService keeps Wavlake playing in the background
    // with notification and lock-screen controls.
    implementation("androidx.media3:media3-session:1.11.1")
    // A video for a DM is compressed before it is locked and sent (DMLockedVideo).
    implementation("androidx.media3:media3-transformer:1.11.1")
    implementation("androidx.media3:media3-effect:1.11.1")

    // ---- JSON ----
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.12.0")

    // ---- Coroutines ----
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")

    // ---- Encrypted Storage ----
    implementation("androidx.security:security-crypto:1.1.0-alpha06")
    implementation("androidx.datastore:datastore-preferences:1.3.0")

    // ---- QR Code ----
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")

    // ---- Home-screen widgets (Glance) ----
    implementation("androidx.glance:glance-appwidget:1.2.0")
    implementation("androidx.glance:glance-material3:1.2.0")

    // ---- Markdown ----
    implementation("com.github.jeziellago:compose-markdown:0.5.4")

    // ---- On-device translation ----
    // "Translate post" uses Mozilla's Bergamot engine and fastText language
    // ID from libnvtranslate.so (build_translate_android.sh), not ML Kit:
    // no Google or Firebase code in the APK. Models come from Mozilla per
    // language on first use; the note text never leaves the phone.

    // ---- Group voice rooms (NIP-29 AV spaces, LiveKit) ----
    // Audio only (service/groups/GroupVoiceService.kt). Brings its own
    // libwebrtc (io.github.webrtc-sdk); the old stream-webrtc went with 1:1 calls (R2).
    implementation("io.livekit:livekit-android:2.31.0")

    // ---- Permissions ----
    implementation("com.google.accompanist:accompanist-permissions:0.37.3")

    // ---- Testing ----
    testImplementation("junit:junit:4.13.2")
    testImplementation("io.mockk:mockk:1.14.11")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
    testImplementation("com.squareup.okhttp3:okhttp-tls:4.12.0")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.11.0")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.6.1")
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    debugImplementation("androidx.compose.ui:ui-tooling")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
