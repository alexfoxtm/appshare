package expo.modules.appsharemirror

import java.text.BreakIterator

/**
 * The Home Terminal's paste policy, kept pure so the JVM suite can prove it.
 *
 * The encoded bytes come from the renderer's own paste encoder
 * (T3TerminalView.nativeEncodePaste). This object only decides whether a paste
 * may read the clipboard, whether it fits the Mac's waiting-input buffer,
 * whether it needs a confirmation, and where one frame may end. Clipboard text
 * is never an input here.
 */
internal object HomeTerminalPaste {
  /**
   * The Mac's waiting-input buffer is 8 chunks of 4096 bytes. A paste admitted
   * under this bound cannot overflow it even if the PTY stops draining;
   * anything already queued counts against it.
   */
  const val MAX_BYTES = 8 * HomeTerminalProtocol.MAX_DATA_BYTES

  /** The wire's and the enqueue path's per-frame limit. */
  const val FRAME_BYTES = HomeTerminalProtocol.MAX_DATA_BYTES

  /** Mode 2004 brackets a paste with these; the renderer writes them. */
  val BRACKETED_START =
    byteArrayOf(0x1b, '['.code.toByte(), '2'.code.toByte(), '0'.code.toByte(), '0'.code.toByte(), '~'.code.toByte())
  val BRACKETED_END =
    byteArrayOf(0x1b, '['.code.toByte(), '2'.code.toByte(), '0'.code.toByte(), '1'.code.toByte(), '~'.code.toByte())

  /**
   * Whether a paste may read the clipboard at all. A paste is user input: it
   * needs the viewer, an opened session, the foreground, the exact live owner
   * and no suspension. Every check is read again after any confirmation.
   */
  fun allowsInput(
    viewerActive: Boolean,
    ready: Boolean,
    suspended: Boolean,
    attached: Boolean,
    appActive: Boolean,
    ownerCurrent: Boolean,
  ): Boolean = viewerActive && ready && !suspended && attached && appActive && ownerCurrent

  /** The paste cap counts the encoded bytes and everything already queued. */
  fun admits(encodedBytes: Int, pendingInputBytes: Int): Boolean {
    if (encodedBytes <= 0 || pendingInputBytes < 0) return false
    return encodedBytes <= (MAX_BYTES - pendingInputBytes).coerceAtLeast(0)
  }

  /**
   * The clipboard text as the encoder should see it: a CRLF pair is one line
   * break, so a Windows-style line runs (and counts) once, not twice.
   */
  fun normalizedText(text: String): String = text.replace("\r\n", "\n")

  /**
   * Commands an unbracketed paste would run: the encoder writes every line
   * break as one CR (Enter), so each CR executes the line before it. The tail
   * after the last CR only reaches the line editor.
   */
  fun commandsRun(encoded: ByteArray): Int = encoded.count { it == 0x0D.toByte() }

  /**
   * A bracketed paste is inert until Enter, so only an unbracketed one asks
   * first - and any line break is enough: one line plus a newline runs the
   * moment the program's prompt returns, even though only one command runs.
   */
  fun needsConfirmation(bracketed: Boolean, encoded: ByteArray): Boolean =
    !bracketed && commandsRun(encoded) > 0

  /** The renderer framed this paste because the remote program asked for it. */
  fun isBracketed(encoded: ByteArray): Boolean =
    encoded.size >= BRACKETED_START.size + BRACKETED_END.size &&
      encoded.copyOfRange(0, BRACKETED_START.size).contentEquals(BRACKETED_START) &&
      encoded.copyOfRange(encoded.size - BRACKETED_END.size, encoded.size)
        .contentEquals(BRACKETED_END)

  /**
   * One paste cut into wire-sized frames, never inside a grapheme cluster, so
   * a dropped tail leaves whole characters. The bracket opener stays in the
   * first frame and the closer in the last. A single cluster longer than a
   * frame is the one exception: the wire limit wins.
   */
  fun frames(encoded: ByteArray): List<ByteArray> {
    if (encoded.isEmpty()) return emptyList()
    if (encoded.size <= FRAME_BYTES) return listOf(encoded)
    val text = String(encoded, Charsets.UTF_8)
    val boundaries = ArrayList<Int>()
    boundaries.add(0)
    val iterator = BreakIterator.getCharacterInstance()
    iterator.setText(text)
    var previous = 0
    var bytes = 0
    var index = iterator.next()
    while (index != BreakIterator.DONE) {
      // One cluster at a time with a running byte offset: never re-encode the
      // whole prefix, which made a large paste quadratic.
      bytes += text.substring(previous, index).toByteArray(Charsets.UTF_8).size
      boundaries.add(bytes)
      previous = index
      index = iterator.next()
    }
    if (boundaries.last() != encoded.size) boundaries.add(encoded.size)
    // The closer is one ESC[201~: a frame may end before it or start with it,
    // never inside it, so a cut paste can only lose the whole closer.
    val closerStart = if (isBracketed(encoded)) encoded.size - BRACKETED_END.size else encoded.size
    val frames = ArrayList<ByteArray>()
    var start = 0
    var boundary = 1
    while (start < encoded.size) {
      var end = start
      while (boundary < boundaries.size && boundaries[boundary] - start <= FRAME_BYTES) {
        if (start < closerStart && boundaries[boundary] > closerStart) break
        end = boundaries[boundary]
        boundary += 1
      }
      if (end == start) {
        end = minOf(start + FRAME_BYTES, encoded.size)
        if (start < closerStart && end > closerStart) end = closerStart
        while (boundary < boundaries.size && boundaries[boundary] <= end) boundary += 1
      }
      frames.add(encoded.copyOfRange(start, end))
      start = end
    }
    return frames
  }
}
