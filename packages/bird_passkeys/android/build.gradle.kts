import com.android.build.api.dsl.LibraryExtension

group = "dev.rubiscolabs.passkeys"
version = "1.0-SNAPSHOT"

plugins {
    id("com.android.library")
}

repositories {
    google()
    mavenCentral()
}

configure<LibraryExtension> {
    namespace = "dev.rubiscolabs.passkeys"
    compileSdk = 35

    defaultConfig {
        minSdk = 30
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    add("implementation", "androidx.credentials:credentials:1.6.0")
    // Brings Google Password Manager in through Google Play services where the
    // system itself does not.
    add("implementation", "androidx.credentials:credentials-play-services-auth:1.6.0")
}
