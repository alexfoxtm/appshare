package expo.modules.kotlin.exception

/** The one Expo type the session uses: a coded failure with a safe message. */
open class CodedException(
  val code: String?,
  message: String?,
  cause: Throwable? = null,
) : RuntimeException(message, cause)
