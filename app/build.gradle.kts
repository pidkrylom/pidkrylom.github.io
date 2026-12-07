plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// Адреса Supabase і ключ беруться з web/config.js, щоб сайт і додаток мали одні налаштування
val webConfig = rootProject.file("web/config.js").readText()
fun configValue(key: String): String =
    Regex("""$key\s*:\s*["']([^"']*)["']""").find(webConfig)?.groupValues?.get(1) ?: ""

android {
    namespace = "ua.pidkrylom"
    compileSdk = 35

    defaultConfig {
        applicationId = "ua.pidkrylom"
        minSdk = 26
        targetSdk = 34
        // Кожна збірка на GitHub отримує новий номер — так додаток знає, що вийшло оновлення
        val run = System.getenv("GITHUB_RUN_NUMBER")?.toIntOrNull() ?: 0
        versionCode = 100 + run
        versionName = "1.$run"
        buildConfigField("String", "SUPABASE_URL", "\"${configValue("SUPABASE_URL")}\"")
        buildConfigField("String", "SUPABASE_ANON_KEY", "\"${configValue("SUPABASE_ANON_KEY")}\"")
        buildConfigField("String", "SITE_URL", "\"${configValue("SITE_URL")}\"")
    }

    signingConfigs {
        getByName("debug") {
            storeFile = file("debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
    }

    buildTypes {
        getByName("debug") {
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("androidx.webkit:webkit:1.12.1")
    implementation("androidx.core:core:1.13.1")
}
