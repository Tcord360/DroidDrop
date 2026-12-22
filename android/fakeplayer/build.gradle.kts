// A stand-in for a music app and for a widget app that controls media. Only for link_e2e.py; it's never published.
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "player"
    compileSdk = 35
    defaultConfig {
        applicationId = "test.droiddrop.player"
        minSdk = 26
        targetSdk = 35
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}
