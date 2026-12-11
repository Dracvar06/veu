plugins { id("com.android.application") }

android {
    namespace = "io.github.dracvar06.veu"
    compileSdk = 37
    defaultConfig {
        applicationId = "io.github.dracvar06.veu"
        minSdk = 31
        targetSdk = 37
        versionCode = 5
        versionName = "1.2.2"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
