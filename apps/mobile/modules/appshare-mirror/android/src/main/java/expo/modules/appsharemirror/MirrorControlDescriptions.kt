package expo.modules.appsharemirror

/**
 * The Android mirror controls this module owns, and the content description
 * each exposes to TalkBack. The JavaScript chrome supplies a translated label
 * when it mounts; these are the native fallbacks, so the picture is never an
 * unnamed stop.
 *
 * A rendering surface is not a control: the streaming texture and the
 * suspended-terminal cover stay out of the accessibility tree instead.
 */
internal enum class MirrorControl(val contentDescription: String) {
  /** The picture: it takes touches, keys and the IME on the Mac's behalf. */
  PICTURE("Mirror picture"),
}
