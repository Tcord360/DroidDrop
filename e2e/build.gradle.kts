// Runs the Android app's real networking code (MacClient.kt) on a plain JVM against a
// DroidDrop server: the real Mac app in the cloud build, or android/app/src/test/mock_mac.py.
plugins {
    kotlin("jvm") version "2.0.21"
}

repositories { mavenCentral() }

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }
java { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }

sourceSets {
    main {
        kotlin.srcDir("../android/app/src/main/java")
        kotlin.include("com/photosync/android/MacClient.kt")
    }
}

dependencies {
    implementation("org.json:json:20240303")
    testImplementation("junit:junit:4.13.2")
}

tasks.test {
    testLogging { events("passed", "failed", "skipped"); showStandardStreams = true; exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
    listOf("DROIDDROP_E2E_HOST", "DROIDDROP_E2E_PORT", "DROIDDROP_E2E_CODE").forEach { k -> System.getenv(k)?.let { environment(k, it) } }
}
