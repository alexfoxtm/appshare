package expo.modules.appsharemirror

import java.text.BreakIterator

/**
 * One committed string as the ordered events the Mac accepts. A text event
 * carries at most [MirrorControlEvent.MAX_TEXT_CODE_POINTS] code points and
 * [MirrorControlEvent.MAX_TEXT_BYTES] UTF-8 bytes and no unit the Mac refuses
 * as text (`ScopedFieldFocus.accepts`), so printable text travels in bounded
 * runs and newline, tab, backspace and delete travel as HID taps in order.
 * Runs are cut only between extended grapheme clusters, and a refused unit is
 * dropped on its own, never with the rest of its cluster or run.
 */
internal object MirrorCommittedText {
  fun events(text: CharSequence): List<MirrorControlEvent> {
    val source = text.toString()
    val events = ArrayList<MirrorControlEvent>()
    val run = StringBuilder()
    var points = 0
    var bytes = 0
    fun flush() {
      if (run.isEmpty()) return
      events += MirrorControlEvent.Text(run.toString())
      run.setLength(0)
      points = 0
      bytes = 0
    }
    fun tap(usage: Int) {
      flush()
      events += MirrorControlEvent.Key(usage, true, 0L)
      events += MirrorControlEvent.Key(usage, false, 0L)
    }
    // Grapheme clusters come from the platform's own UAX #29 iterator, so an
    // emoji sequence, a flag or a base with its marks is never cut.
    val clusters = BreakIterator.getCharacterInstance()
    clusters.setText(source)
    var start = clusters.first()
    var end = clusters.next()
    while (end != BreakIterator.DONE) {
      val cluster = source.substring(start, end)
      when (cluster) {
        "\r\n", "\r", "\n" -> tap(MirrorHid.RETURN)
        "\t" -> tap(MirrorHid.TAB)
        "\b" -> tap(MirrorHid.BACKSPACE)
        "\u007f" -> tap(MirrorHid.DELETE_FORWARD)
        else -> {
          // Keep the cluster's other units even when one of them is refused.
          val kept = StringBuilder()
          var index = 0
          while (index < cluster.length) {
            val codePoint = cluster.codePointAt(index)
            if (!refused(codePoint)) kept.appendCodePoint(codePoint)
            index += Character.charCount(codePoint)
          }
          if (kept.isNotEmpty()) {
            val keptPoints = kept.codePointCount(0, kept.length)
            val keptBytes = kept.toString().toByteArray(Charsets.UTF_8).size
            if (points + keptPoints > MirrorControlEvent.MAX_TEXT_CODE_POINTS ||
              bytes + keptBytes > MirrorControlEvent.MAX_TEXT_BYTES
            ) {
              flush()
            }
            // What is left of one cluster over the bound cannot travel as text.
            if (keptPoints <= MirrorControlEvent.MAX_TEXT_CODE_POINTS &&
              keptBytes <= MirrorControlEvent.MAX_TEXT_BYTES
            ) {
              run.append(kept)
              points += keptPoints
              bytes += keptBytes
            }
          }
        }
      }
      start = end
      end = clusters.next()
    }
    flush()
    return events
  }

  /** The Mac's text character rule, plus an unpaired surrogate. */
  private fun refused(codePoint: Int): Boolean =
    codePoint < 0x20 || codePoint in 0x7f..0x9f || codePoint == 0x2028 || codePoint == 0x2029 ||
      codePoint in 0xf700..0xf8ff || codePoint in 0xd800..0xdfff
}
