plugins {
  kotlin("jvm") version "2.2.21"
}

// The checked module, read in place from the exact-pin tree (5f3c7c25 extract).
// Only the pure-JVM sources are compiled: the Expo/Android glue needs the
// Android SDK and expo-modules-core.
val module = file(
  "/Users/AleksandrSlobodanyuk/orca/tmp/appshare-mobile-070/galaxy-jni-acceptance/tree/apps/mobile/modules/appshare-network/android",
)

sourceSets {
  main {
    kotlin.srcDir(module.resolve("src/main/java/sill/protocol"))
    kotlin.srcDir(module.resolve("src/main/java/expo/modules/appsharenetwork"))
    kotlin.exclude(
      "AppShareNetworkModule.kt",
      "DeviceKeyStore.kt",
      "NetworkRuntime.kt",
      "NoBackupStore.kt",
    )
    // Pure-Java JNI entry class (no Android imports). Compiling it lets the
    // offline smoke check the declared native surface without loading the .so.
    java.srcDir(module.resolve("src/main/java/sill/android/embedded"))
    java.include("NativeNode.java")
  }
  test {
    kotlin.srcDir(module.resolve("src/test/java/expo/modules/appsharenetwork"))
    java.srcDir("src/test/java")
  }
}

kotlin {
  jvmToolchain(17)
}

dependencies {
  testImplementation("junit:junit:4.13.2")
}

tasks.test {
  useJUnit()
  testLogging {
    events("passed", "skipped", "failed")
    exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
  }
}
