plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.photosync.android"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.photosync.android"
        minSdk = 26
        targetSdk = 35
        // The cloud build sets BUILD_NUMBER; the update button compares it.
        val build = (System.getenv("BUILD_NUMBER") ?: "1").toInt()
        versionCode = build
        versionName = "1.0.$build"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // The update test points this at a stand-in for GitHub.
        val updates = System.getenv("UPDATE_BASE") ?: "https://github.com/Tcord360/DroidDrop/releases/download/latest"
        buildConfigField("String", "UPDATE_BASE", "\"$updates\"")
    }

    signingConfigs {
        // Every build must be signed with the SAME key, or Android refuses the update
        // (and only uninstalling would help, which wipes settings). The cloud build
        // writes the key from the ANDROID_KEYSTORE secret to the path below.
        create("stable") {
            val ks = System.getenv("ANDROID_KEYSTORE_PATH")
            storeFile = if (ks != null) file(ks) else file(System.getProperty("user.home") + "/.android/debug.keystore")
            if (!storeFile!!.exists()) storeFile = null
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            val stable = signingConfigs.getByName("stable")
            signingConfig = if (stable.storeFile != null) stable else signingConfigs.getByName("debug")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true; buildConfig = true }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.work:work-runtime-ktx:2.10.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303") // real org.json for JVM tests

    // Emulator tests (run by the cloud build)
    androidTestImplementation(platform("androidx.compose:compose-bom:2024.12.01"))
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test:rules:1.6.1")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
