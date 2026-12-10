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
        maven { url = uri("https://maven.aliyun.com/repository/google") }
        maven { url = uri("https://maven.aliyun.com/repository/public") }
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

// 旧插件（如 file_picker 8.3.7）硬编码 compileSdk 34，而其依赖要求 36。
// 在项目求值完成后统一覆盖为 36，避免改动 pub 缓存。
gradle.beforeProject {
    afterEvaluate {
        extensions.findByName("android")?.let { android ->
            android.javaClass.methods
                .firstOrNull {
                    it.name == "setCompileSdk" &&
                        it.parameterTypes.size == 1 &&
                        it.parameterTypes[0].simpleName in setOf("int", "Integer")
                }
                ?.invoke(android, 36)
        }
    }
}
