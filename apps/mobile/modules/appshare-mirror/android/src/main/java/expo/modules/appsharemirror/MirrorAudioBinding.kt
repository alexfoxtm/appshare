package expo.modules.appsharemirror

/**
 * The exact identity of one whole-display Mirror presentation that sound or
 * microphone work may act on: the native owner, the route focus, the Mac
 * launch, the display and picture generation, and the local revision that
 * rotates whenever the target or the Mac's offer changes.
 *
 * Equality is the staleness check. A handle that is not the current one is
 * never used for a press, an arm or a write, and an old Stop cannot silence a
 * successor. There is no window field on purpose: these are whole-display
 * Mirror features, never shared-window or Terminal ones. A null binding at a
 * policy means the app is not foreground, the route is gone or the picture was
 * replaced; the policy then does nothing.
 */
internal data class MirrorAudioBinding(
  val owner: Int,
  val focusId: String,
  val launchID: String,
  val display: String,
  val pictureScope: String,
  val displayGeneration: Long,
  val revision: Long,
) {
  init {
    require(owner > 0)
    require(focusId.isNotEmpty())
    require(MirrorMirrorGrant.isDisplayID(launchID))
    require(MirrorMirrorGrant.isDisplayID(display))
    require(MirrorMirrorGrant.isDisplayID(pictureScope))
    require(pictureScope != display && launchID != display && launchID != pictureScope)
    require(displayGeneration >= 0)
    require(revision >= 0)
  }

  fun admitsToken(token: String): Boolean =
    MirrorMirrorGrant.isDisplayID(token) && token != launchID && token != display && token != pictureScope
}
