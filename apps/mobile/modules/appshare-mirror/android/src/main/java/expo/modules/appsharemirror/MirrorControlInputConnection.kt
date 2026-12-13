package expo.modules.appsharemirror

import android.view.KeyEvent
import android.view.inputmethod.BaseInputConnection

/**
 * The IME target for one live control grant. It captures the lease and the
 * editor generation it was created under, and every callback is checked
 * against both: a delayed commit, deletion or key edge from an editor whose
 * grant was replaced, whose presentation was lost or whose view dismissed it
 * is discarded instead of reaching the next grant. Composing (marked) text is
 * held here and never sent; only a commit becomes a kind 8 text or key event.
 * Suggestions are off in the editor attributes, and the session rechecks
 * every event against the lease at enqueue and at write commit.
 */
internal class MirrorControlInputConnection(
  private val host: AppShareMirrorView,
  internal val lease: MirrorControlLease,
  private val generation: Long,
) : BaseInputConnection(host, false) {
  private val composing = StringBuilder()
  @Volatile private var closed = false

  // Also runs on the socket writer. Never inspect or mutate Android UI here.
  private fun stillCurrent(): Boolean = !closed && host.isEditorGeneration(generation)

  /** True while this editor's captured lease and presentation are still live. */
  private fun current(): Boolean {
    if (closed) return false
    if (host.controlEditorCurrent(lease, generation)) return true
    host.retireEditor(this)
    return false
  }

  /** Retire this editor: no later callback of it may send anything. */
  fun invalidate() {
    if (closed) return
    closed = true
    composing.clear()
    host.forgetEditor(this)
  }

  override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
    if (!current()) return true
    composing.clear()
    if (text != null) host.commitControlText(text, lease, generation)
    return true
  }

  override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean {
    if (!current()) return true
    composing.clear()
    if (text != null) composing.append(text)
    return true
  }

  override fun setComposingRegion(start: Int, end: Int): Boolean = current()

  override fun finishComposingText(): Boolean {
    composing.clear()
    return true
  }

  override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
    if (!current()) return true
    // One bounded action per call: both directions share one reservation and
    // every tap is still admitted as a complete pair.
    host.tapControlDeleteKeys(
      beforeLength.coerceIn(0, MAX_DELETES),
      afterLength.coerceIn(0, MAX_DELETES),
      lease,
    ) { stillCurrent() }
    return true
  }

  override fun sendKeyEvent(event: KeyEvent): Boolean {
    if (!current()) return true
    return host.handleControlKey(event, lease) { stillCurrent() }
  }

  override fun closeConnection() {
    // The IME closed its own connection. Only the still-current editor may
    // balance the edges it holds and clear its presentation; a replaced one
    // is already inert.
    if (!closed && host.ownsEditor(this)) host.keyboardClosed(this)
    invalidate()
    super.closeConnection()
  }

  private companion object {
    const val MAX_DELETES = 64
  }
}
