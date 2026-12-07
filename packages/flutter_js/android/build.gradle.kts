// Patched for Android Gradle Plugin 9 (built-in Kotlin, compileSdk required).
// Upstream flutter_js 0.8.7 (MIT): https://pub.dev/packages/flutter_js
group = "io.abner.flutter_js"
version = "1.0-SNAPSHOT"

plugins {
    id("com.android.library")
}

allprojects {
    repositories {
        google()
        mavenCentral()
        maven { url = uri("https://jitpack.io") }
    }
}

android {
    namespace = "io.abner.flutter_js"
    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        minSdk = 23
        ndk {
            abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86", "x86_64")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("com.github.fast-development.android-js-runtimes:fastdev-jsruntimes-quickjs:0.3.6")
}
