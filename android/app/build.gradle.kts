import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) {
        load(FileInputStream(keystorePropertiesFile))
    }
}
val hasReleaseKeystore = keystorePropertiesFile.exists()
val releaseKeystoreFile = keystoreProperties.getProperty("storeFile")
    ?.let { storeFilePath -> rootProject.file(storeFilePath) }
val releaseKeystorePath = releaseKeystoreFile?.absolutePath
    ?: "missing storeFile in android/key.properties"
val releaseBuildRequested = gradle.startParameter.taskNames.any { task ->
    task.contains("release", ignoreCase = true)
}

if (releaseBuildRequested && !hasReleaseKeystore) {
    throw GradleException(
        "Release builds require android/key.properties with a private upload " +
            "keystore. Copy android/key.properties.example and configure it " +
            "before building a release artifact.",
    )
}

if (releaseBuildRequested && releaseKeystoreFile?.isFile != true) {
    throw GradleException(
        "Release keystore file was not found at $releaseKeystorePath. " +
            "Check storeFile in android/key.properties. On Windows, use " +
            "forward slashes or escape backslashes.",
    )
}

android {
    namespace = "com.langrage.langrage_mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    defaultConfig {
        applicationId = "com.langrage.langrage_mobile"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }
    signingConfigs {
        releaseKeystoreFile?.let { keystore ->
            create("release") {
                storeFile = keystore
                storePassword = keystoreProperties["storePassword"] as String
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
            }
        }
    }
    buildTypes {
        getByName("release") {
            isMinifyEnabled = true
            isShrinkResources = true
            // AGP's getDefaultProguardFile resolves against android/app/build,
            // while Flutter relocates AGP outputs to the repository build/
            // directory. R8 still consumes Flutter/plugin consumer rules and
            // the app-specific file below without that broken default path.
            proguardFiles("proguard-rules.pro")
            // Release tasks fail before reaching this point when the keystore
            // is missing. Never silently fall back to the debug certificate.
            signingConfig = signingConfigs.findByName("release")
        }
    }
    packaging {
        resources {
            // PDFBox pulls in Bouncy Castle's post-quantum parameter files, but
            // PDF text extraction never uses those algorithms. They account for
            // roughly 4 MB of every APK.
            excludes += "org/bouncycastle/pqc/**"
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    testImplementation("junit:junit:4.13.2")
}

kotlin { jvmToolchain(17) }
flutter { source = "../.." }

// AGP 9.1 writes its extracted default ProGuard files under Flutter's relocated
// build directory, but minifyReleaseWithR8 still resolves them from
// android/app/build. Bridge the generated file until the upstream path
// handling is fixed. This keeps R8 enabled instead of falling back to an
// unminified release.
tasks.configureEach {
    if (name == "minifyReleaseWithR8") {
        dependsOn("extractProguardFiles")
        doFirst {
            val sourceDir = rootProject.layout.buildDirectory
                .dir("app/intermediates/default_proguard_files/global")
                .get().asFile
            val source = sourceDir.listFiles()
                ?.firstOrNull { it.name.startsWith("proguard-android-optimize.txt") }
                ?: throw GradleException(
                    "R8 default ProGuard file was not generated under $sourceDir",
                )
            val target = file(
                "build/intermediates/default_proguard_files/global/${source.name}",
            )
            target.parentFile.mkdirs()
            source.copyTo(target, overwrite = true)
        }
    }
}
