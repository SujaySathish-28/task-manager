plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.taskflow.taskflow_mobile"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.taskflow.taskflow_mobile"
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

    packaging {
        jniLibs {
            // sherpa_onnx bundles its own libonnxruntime.so (1.28.2) and the
            // explicit onnxruntime-android dependency ships one too (1.28.0).
            // The Java ONNX Runtime API used by OpenWakeWordEngine comes from
            // the 1.28.0 AAR, while sherpa's newer runtime is kept because
            // sherpa_onnx requires it. The copies under src/main/jniLibs are
            // the AAR's 16 KB-aligned JNI libraries retargeted to ELF symbol
            // version VERS_1.28.2 (both the version-need name and its vna_hash
            // 0x027bfe82 in .gnu.version_r) so they resolve against the
            // bundled runtime.
            // Keep the sherpa-bundled native library: sherpa's JNI code is
            // compiled against it, and the 1.28.0 Java bindings remain
            // compatible through ONNX Runtime's stable C API.
            pickFirsts += "**/libonnxruntime.so"
            pickFirsts += "**/libonnxruntime4j_jni.so"
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.28.0")
}

flutter {
    source = "../.."
}
