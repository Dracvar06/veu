plugins { id("com.android.application") }

android {
    namespace = "io.github.dracvar06.veu"
    compileSdk = 37
    defaultConfig {
        applicationId = "io.github.dracvar06.veu"
        minSdk = 31
        targetSdk = 37
        versionCode = 6
        versionName = "1.3"
        ndk { abiFilters += "arm64-v8a" }
        externalNativeBuild { cmake { arguments += listOf("-DANDROID_STL=c++_static", "-DCMAKE_BUILD_TYPE=Release") } }
    }
    ndkVersion = "30.0.16248370"
    externalNativeBuild { cmake { path = file("src/main/cpp/CMakeLists.txt"); version = "3.31.6" } }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
