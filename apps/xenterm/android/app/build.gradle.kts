plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.xenterm.xenterm_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.xenterm.xenterm_app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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

// ── Rust bridge ────────────────────────────────────────────────────────────
// The core lives in Rust; `tool/build_android_native.sh` cross-compiles it with
// the NDK and stages `jniLibs/<abi>/libxenterm_bridge.so` before Gradle packages
// the APK. The Dart side opens that library by name (see
// lib/bridge/native_bridge.dart), so it has to be inside the APK.
val buildRustBridge by tasks.registering(Exec::class) {
    group = "build"
    description = "Cross-compiles the Rust core into jniLibs for the target ABIs"

    val appDir = project.projectDir          // apps/xenterm/android/app
    val desktopDir = appDir.parentFile.parentFile // apps/xenterm
    workingDir = desktopDir

    commandLine("bash", "tool/build_android_native.sh", "--release")

    // The NDK is located from ANDROID_SDK_ROOT/ANDROID_HOME by the script
    // itself (AGP 9 deprecates reading it off the android extension here).
    environment("CARGO_TARGET_DIR", layout.buildDirectory.dir("cargo-target").get().asFile.absolutePath)
}

tasks.configureEach {
    if (name == "preBuild") {
        dependsOn(buildRustBridge)
    }
}
