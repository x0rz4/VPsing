import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 发布签名从 android/key.properties 读取（本地与 CI 均不入库），
// 文件不存在时回退 debug 签名，保证 clone 后开箱可跑。
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.vpsing.vpsing"
    compileSdk = 36
    // Match the NDK used by the Rust build (r28c) so C++/JNI packaging is
    // deterministic. Only honour ANDROID_NDK_HOME when it really points at
    // that version: GitHub runners preset the variable to an older NDK, and
    // Gradle rejects a path whose version differs from ndkVersion.
    ndkVersion = "28.2.13676358"
    System.getenv("ANDROID_NDK_HOME")?.takeIf { it.isNotBlank() }?.let { path ->
        val props = file("$path/source.properties")
        if (props.isFile && props.readText().contains("Pkg.Revision = $ndkVersion")) {
            ndkPath = path
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.vpsing.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
    implementation("com.tencent:mmkv:2.4.0")
    testImplementation("junit:junit:4.13.2")
}

flutter {
    source = "../.."
}

// A Flutter-only build can reuse an old libvpcore.so even when the Kotlin
// bridge changed. Check the actual exports, including in single-ABI builds.
val vpCoreNdkDirectory = androidComponents.sdkComponents.ndkDirectory
val verifyVpCoreJni by tasks.registering {
    val jniRoot = layout.projectDirectory.dir("src/main/jniLibs")
    val bridge = layout.projectDirectory.file("src/main/kotlin/com/vpcore/VPCore.kt")
    val ndkRoot = vpCoreNdkDirectory
    val targets = providers.gradleProperty("target-platform")
        .orElse("android-arm,android-arm64,android-x64")
    inputs.files(jniRoot.asFileTree.matching { include("*/libvpcore.so") }, bridge)
    inputs.property("targets", targets)
    doLast {
        val abiNames = mapOf("android-arm" to "armeabi-v7a", "android-arm64" to "arm64-v8a",
            "android-x64" to "x86_64")
        val abis = targets.get().split(',').mapNotNull { abiNames[it.trim()] }.toSet()
        check(abis.isNotEmpty()) { "Unsupported Android targets: ${targets.get()}" }
        val readelf = ndkRoot.get().asFile.resolve("toolchains/llvm/prebuilt").walkTopDown()
            .maxDepth(3).firstOrNull { it.name == "llvm-readelf" || it.name == "llvm-readelf.exe" }
            ?: error("Android NDK llvm-readelf is required to verify vp_core")
        val expected = Regex("""external\s+fun\s+(\w+)\(""").findAll(bridge.asFile.readText())
            .map { "Java_com_vpcore_VPCore_" + it.groupValues[1] }.toSet()
        check(expected.isNotEmpty()) { "No JNI methods found in VPCore.kt" }
        for (abi in abis) {
            val so = jniRoot.file("$abi/libvpcore.so").asFile
            val rebuild = "On Linux run bash tool/build_cloud_android.sh, or rebuild with tool/fetch_vpcore.sh and tool/build_vpcore.sh"
            check(so.isFile) { "Missing $so. $rebuild" }
            val process = ProcessBuilder(readelf.absolutePath, "--dyn-syms", "--wide", so.absolutePath)
                .redirectErrorStream(true).start()
            val symbols = process.inputStream.bufferedReader().useLines { lines ->
                lines.map { it.trim().split(Regex("""\s+""")) }
                    .filter { it.size >= 8 && it[4] == "GLOBAL" && it[5] == "DEFAULT" && it[6] != "UND" }
                    .map { it[7] }.toSet()
            }
            check(process.waitFor() == 0) { "Cannot read JNI exports in $so" }
            val missing = expected - symbols
            check(missing.isEmpty()) { "$abi libvpcore.so missing: $missing. $rebuild" }
        }
    }
}
tasks.named("preBuild") { dependsOn(verifyVpCoreJni) }
