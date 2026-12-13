import java.io.ByteArrayOutputStream
import javax.inject.Inject
import org.gradle.process.ExecOperations

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose") version "2.4.21"
}

val appVersion = rootProject.file("../../VERSION").readText().trim()
// Galaxy receives the debug-signed package as an in-place update. Only the distribution
// builder opts into shrinking; an ordinary Gradle debug build remains a developer build.
val optimizeGalaxyPackage = providers.gradleProperty("appshareOptimizeGalaxy").orNull == "true"
require(providers.gradleProperty("versionName").orNull.let { it == null || it == appVersion }) {
    "AppShare versionName must match VERSION ($appVersion). Update VERSION before building another release."
}
require(!providers.gradleProperty("versionCode").isPresent) {
    "AppShare allocates a new Android build number for every package. Remove -PversionCode."
}

abstract class AppShareBuildNumber : DefaultTask() {
    @get:InputFile
    abstract val allocator: RegularFileProperty

    @get:Input
    abstract val packagingTaskPaths: ListProperty<String>

    @get:OutputFile
    abstract val outputFile: RegularFileProperty

    @get:Inject
    abstract val execOperations: ExecOperations
    private val buildGraph = project.gradle.taskGraph

    init {
        outputs.upToDateWhen { false }
        notCompatibleWithConfigurationCache("AppShare reserves a fresh build number for each packaging task graph.")
    }

    @TaskAction
    fun allocate() {
        val packagesApp = buildGraph.allTasks.any { it.path in packagingTaskPaths.get() }
        val output = ByteArrayOutputStream()
        execOperations.exec {
            commandLine(buildList {
                add("python3")
                add(allocator.get().asFile.absolutePath)
                add("android")
                if (!packagesApp) add("--peek")
            })
            standardOutput = output
        }
        val number = output.toString(Charsets.UTF_8).trim()
        require(number.toIntOrNull()?.let { it in 1..2_100_000_000 } == true) {
            "AppShare Android allocator returned an invalid versionCode."
        }
        outputFile.get().asFile.apply {
            parentFile.mkdirs()
            writeText(number + "\n")
        }
        if (packagesApp) logger.lifecycle("AppShare Android build {}", number)
    }
}

val reserveBuildNumber = tasks.register<AppShareBuildNumber>("reserveAppShareBuildNumber") {
    allocator.set(rootProject.layout.projectDirectory.file("../../scripts/next-build-number.py"))
    packagingTaskPaths.convention(emptyList())
    outputFile.set(layout.buildDirectory.file("generated/appshareVersion/version-code.txt"))
}

androidComponents.onVariants { variant ->
    val variantName = variant.name.replaceFirstChar { it.uppercaseChar() }
    val taskPrefix = project.path
    reserveBuildNumber.configure {
        packagingTaskPaths.addAll(
            "$taskPrefix:package$variantName", "$taskPrefix:bundle$variantName",
            "$taskPrefix:assemble$variantName", "$taskPrefix:install$variantName",
            "$taskPrefix:package${variantName}Bundle", "$taskPrefix:sign${variantName}Bundle"
        )
    }
    val buildNumber = reserveBuildNumber.map { it.outputFile.get().asFile.readText().trim().toInt() }
    variant.outputs.forEach { it.versionCode.set(buildNumber) }
}

// Release signing from the environment (scripts/release.sh reads the password from the macOS
// keychain). Without it a release build is unsigned, as on CI.
val keystorePath: String? = System.getenv("SILL_KEYSTORE")
val keystorePassword: String? = System.getenv("SILL_KEYSTORE_PASSWORD")
val embeddedNdkVersion = "29.0.14206865"
val embeddedNetwork = rootProject.file("../../network")
val generatedNetwork = layout.buildDirectory.dir("generated/appshareNetwork")
val signInAssets = layout.buildDirectory.dir("generated/appleSignIn/assets")
val packageSignIn = tasks.register<Sync>("packageSignIn") {
    from(embeddedNetwork.resolve("signin")) {
        include("index.html", "THIRD_PARTY_NOTICES.txt")
        into("signin")
    }
    into(signInAssets)
}
val upstreamNotices = listOf(rootProject.file("LICENSE"), rootProject.file("NOTICE"))

android {
    namespace = "sill.android"
    compileSdk = 37
    ndkVersion = embeddedNdkVersion
    buildFeatures.buildConfig = true
    buildFeatures.compose = true
    sourceSets["main"].jniLibs.directories.add(generatedNetwork.get().dir("jniLibs").asFile.path)
    sourceSets["main"].assets.directories.add(generatedNetwork.get().dir("assets").asFile.path)
    sourceSets["main"].assets.directories.add(signInAssets.get().asFile.path)
    sourceSets["debug"].java.directories.add("src/debug/kotlin")

    defaultConfig {
        applicationId = "dev.appshare.android"
        minSdk = 30          // TLS 1.3 and ALPN on SSLSocket; WindowInsets.Type and insetsController
        targetSdk = 36
        versionName = appVersion
        ndk {
            abiFilters += setOf("arm64-v8a", "x86_64")
        }
    }

    signingConfigs {
        if (keystorePath != null && keystorePassword != null) {
            create("release") {
                storeFile = file(keystorePath)
                storePassword = keystorePassword
                keyAlias = System.getenv("SILL_KEY_ALIAS") ?: "upload"
                keyPassword = keystorePassword
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("release")
        }
        debug {
            applicationIdSuffix = ".debug"
            if (optimizeGalaxyPackage) {
                optimization { enable = true }
                proguardFiles("proguard-rules.pro")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    lint {
        abortOnError = true
        warningsAsErrors = false
    }

    testOptions {
        unitTests.isIncludeAndroidResources = true
    }
}

val embeddedSdk = androidComponents.sdkComponents.sdkDirectory
val buildEmbeddedNetwork = tasks.register<Exec>("buildEmbeddedNetwork") {
    notCompatibleWithConfigurationCache("The embedded network builder uses the current installed toolchains.")
    inputs.dir(embeddedNetwork)
    inputs.files(upstreamNotices)
    outputs.dir(generatedNetwork)
    // The builder checks its content-addressed cache against the installed Go and NDK toolchains.
    outputs.upToDateWhen { false }
    environment("ANDROID_NDK_HOME", embeddedSdk.get().dir("ndk/$embeddedNdkVersion").asFile)
    commandLine(embeddedNetwork.resolve("build.sh"), "android", generatedNetwork.get().asFile)
    doLast {
        val notices = generatedNetwork.get().dir("assets/ThirdPartyNotices").asFile
        for (source in upstreamNotices) {
            source.copyTo(notices.resolve(source.name), overwrite = true)
        }
    }
}
tasks.named("preBuild") {
    dependsOn(buildEmbeddedNetwork, packageSignIn)
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.16.1")
    implementation("androidx.core:core:1.15.0")
    implementation(project(":protocol"))
    implementation("androidx.compose.foundation:foundation:1.10.5")
    implementation("androidx.compose.material3:material3:1.5.0")
    implementation("androidx.compose.material3.adaptive:adaptive:1.2.0")
    implementation("dev.chrisbanes.haze:haze:1.7.3")
    implementation("androidx.window:window:1.3.0")
    implementation("androidx.window:window-java:1.3.0")
    implementation("androidx.activity:activity:1.13.0")
    implementation("androidx.camera:camera-camera2:1.6.2")
    implementation("androidx.camera:camera-lifecycle:1.6.2")
    implementation("androidx.camera:camera-view:1.6.2")
    implementation("com.google.zxing:core:3.5.4")
}
