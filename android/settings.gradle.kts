pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}

include(":app")

// Gradle 9 requires writable subproject directories. The Nix SDK's bundled
// integration_test plugin is immutable; build from an unchanged local copy.
findProject(":integration_test")?.let { plugin ->
    if (!plugin.projectDir.canWrite()) {
        val writableDir = file("../build/android-sdk-plugins/integration_test")
        writableDir.deleteRecursively()
        plugin.projectDir.copyRecursively(writableDir, overwrite = true)
        plugin.projectDir = writableDir
    }
}
