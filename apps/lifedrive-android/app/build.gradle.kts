plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "uk.inoku.lifedrive"
    // Compose 1.13 (BOM 2026.12) requires compiling against API 37.1 or later.
    compileSdk { version = release(37) { minorApiLevel = 1 } }
    flavorDimensions += "distribution"
    defaultConfig {
        applicationId = "uk.inoku.lifedrive"
        minSdk = 29
        targetSdk = 36
        versionCode = 45
        versionName = "0.1.42"
        // Ship arm64 only; every other ABI of the bundled ML Kit barcode model
        // is dead weight, and 32-bit phone holdouts move on to new devices.
        ndk { abiFilters += listOf("arm64-v8a") }
    }
    productFlavors {
        create("googlePlay") {
            dimension = "distribution"
            // Store releases advance independently of the direct package.
            versionCode = 45
            versionName = "0.1.42"
        }
        create("china") {
            dimension = "distribution"
            // Xiaomi, Tencent and Huawei stores update through the store; this
            // flavor carries no self-updater, like the Google Play build.
            versionCode = 39
            versionName = "0.1.36"
        }
        create("direct") {
            dimension = "distribution"
        }
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended-android:1.7.8")
    implementation("androidx.work:work-runtime-ktx:2.12.0")
    implementation("androidx.documentfile:documentfile:1.1.0")
    implementation("androidx.camera:camera-camera2:1.7.0")
    implementation("androidx.camera:camera-lifecycle:1.7.0")
    implementation("androidx.camera:camera-view:1.7.0")
    // camera-view still depends on appcompat 1.1.0, which brings fragment 1.1.0; Play flags that as an
    // outdated SDK. Constraints raise only versions already in the graph, so no unused library is added.
    constraints {
        implementation("androidx.appcompat:appcompat:1.8.0") { because("camera-view pulls in appcompat 1.1.0") }
        implementation("androidx.fragment:fragment:1.9.1") { because("appcompat 1.1.0 pulls in fragment 1.1.0") }
    }
    // Bundle the QR model so scanning works immediately, including on non-Play devices.
    implementation("com.google.mlkit:barcode-scanning:17.3.0")
    // Draws the invitation QR code shown when pairing another device (ML Kit above only reads codes).
    implementation("com.google.zxing:core:3.5.4")
    // Pinch, pan, double-tap and fling for the full-screen photo viewer.
    implementation("me.saket.telephoto:zoomable:0.19.0")
    // Plays WMV, AVI and FLV, which Android's own player cannot open, as MobileVLCKit does on iOS.
    // 3.7.8's arm64 libraries are 16 KB page-aligned, as Google Play requires.
    implementation("org.videolan.android:libvlc-all:3.7.8")
    implementation("org.bouncycastle:bcprov-jdk18on:1.87")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
}
