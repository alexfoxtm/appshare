package expo.modules.kotlin.exception

/**
 * Harness-owned stand-in for the one ExpoModulesCore type the session names,
 * so MirrorSession.kt compiles on a plain JVM. It is never thrown or caught
 * by shape: MirrorModuleError is the only subclass and tests assert its own
 * code and message.
 */
open class CodedException(val code: String?, message: String?, cause: Throwable?) :
  Exception(message, cause)
