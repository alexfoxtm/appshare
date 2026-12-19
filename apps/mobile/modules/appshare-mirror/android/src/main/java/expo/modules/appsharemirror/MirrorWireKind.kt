package expo.modules.appsharemirror

/**
 * Wire kinds the module speaks (from `StreamMessage.Kind` on the host).
 * The module invents no second wire protocol: every outbound message uses
 * one of these kinds, with the host's own field names.
 */
enum class MirrorWireKind(val value: Int) {
  PARAMETER_SETS(0), // in: HEVC parameter sets
  FRAME(1), // in: one HEVC access unit, length-prefixed NALs (hvcC style)
  WINDOW_LIST(2), // in: windows, the offer, lock state
  SELECT_SOURCE(6), // out: what to stream
  INPUT(8), // out: pointer, scroll, text or key aimed at the stream
  VIEWPORT(9), // out: the pane size and wanted rate — §6 rules it
  PING(10), // out: link probe on the ordinary Mirror route; the host echoes it
  PONG(11), // in: the host's echo of one ping payload
  CURSOR_SHAPE(14), // in: the Mac's current cursor image
  WINDOW_COMMAND(15), // never sent by this contract
  HOST_SETTINGS(16), // in: settings state
  CHANGE_SETTINGS(17), // out: one control's fields plus a token
  MAC_INFO(18), // in: who this Mac is, signed
  PAIR_RESULT(20), // in: the answer to the pairing code
  PAIRING_WANTED(21), // out: "show your pairing code"
  GOODBYE(22), // in: why the host is closing this session
  HELLO(23), // out, first: who this device is
  MAC_POINTER(26), // in: where the Mac's pointer is
  /** Out: one exact Space gesture, the Mac's `TrackpadGesture` (kind 28). */
  TRACKPAD_GESTURE(28),
  NEXT_DISPLAY(47), // out: move the Desktop to the next display
  KEYFRAME_REQUEST(44), // out: this picture was interrupted, send a keyframe
  SCOPED_FIELD_FOCUS(207), // in: Mac reply to a tagged desktop tap
  AUDIO(43), // in: scoped desktop AAC-ELD
  MICROPHONE(48), // out: scoped mic claim, PCM and end
  AUDIO_LISTEN(204),
  MIRROR_AUDIO(223),
  WINDOW_PICKER(202), // out: ask for / choose from the window list
  WINDOW_ARTWORK(215), // in: one app icon for a published window choice
  VIEWER_MODE_REQUEST(216), // out: screen selection or Mac approval request
  TERMINAL(210), // in/out: Mac Terminal attachment on the dedicated channel
  FILE(209), // in/out: file transfer on the dedicated Files channel
  /** In: the Mac's text focus, `TextInputFocus` JSON, on the ordinary Mirror link only. */
  TEXT_INPUT_FOCUS(225),

  ;

  companion object {
    private val byValue = entries.associateBy { it.value }

    /** The kind a wire number names, or null for one this build does not know. */
    fun fromWire(value: Int): MirrorWireKind? = byValue[value]
  }
}
