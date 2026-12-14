import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Signing key lives outside git: android/key.properties + android/app/*.jks
// (both ignored). Without them, builds fall back to the default debug key.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) load(FileInputStream(file))
}
val hasAppKey = keystoreProperties.getProperty("storeFile") != null

android {
    namespace = "com.expense.tracker"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Required by flutter_local_notifications for scheduled notifications.
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.expense.tracker"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasAppKey) {
            create("app") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    // flutter_gemma ships native libraries for features this app does not
    // use; only LiteRT-LM (libLiteRtLm*, for the .litertlm Gemma 4 model)
    // is needed. Dropping the rest keeps the download small.
    packaging {
        jniLibs {
            excludes += listOf(
                "lib/*/libqdrant_edge_ffi.so", // on-device vector store (RAG)
                "lib/*/libmediapipe_tasks_vision_jni.so", // image input
                "lib/*/libmediapipe_tasks_vision_image_generator_jni.so", // image generation
                "lib/*/libimagegenerator_gpu.so", // image generation (GPU)
                "lib/*/libllm_inference_engine_jni.so", // MediaPipe .task models
                "lib/*/libQnn*.so", // Qualcomm NPU backend (never requested)
                "lib/*/libVkLayer_khronos_validation.so", // Vulkan debug layer
            )
        }
    }

    buildTypes {
        val signing = signingConfigs.getByName(if (hasAppKey) "app" else "debug")
        debug {
            signingConfig = signing
        }
        release {
            signingConfig = signing
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
