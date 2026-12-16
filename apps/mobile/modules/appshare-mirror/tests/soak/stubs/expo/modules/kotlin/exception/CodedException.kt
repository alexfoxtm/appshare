package expo.modules.kotlin.exception

/**
 * Offline-soak stub of the Expo boundary MirrorModuleError extends. Matches
 * the call shape (code, message, cause); never shipped.
 */
open class CodedException(val code: String, message: String?, cause: Throwable?) : Exception(message, cause)
