package expo.modules.appsharehome

/**
 * The failure reported when the two-minute choose window closes. An empty
 * discovery result is the only case that means no Mac was found: once a Mac
 * was visible, the window expired instead of discovery coming up empty.
 */
internal fun chooseWindowFailure(uncertain: Boolean, selected: Boolean, candidates: Int): String = when {
  uncertain -> "unconfirmed"
  selected || candidates > 0 -> "expired"
  else -> "none"
}

/**
 * A hinge in the pairing content's coordinates, in pixels. [vertical] is the
 * book crease; a horizontal hinge is the tabletop one. The activity fills
 * this from the window's folding feature, so the geometry stays free of
 * Android types and runs in the plain JVM test. [separating] and [occluding]
 * mirror the feature's flags: either one means content under the hinge is
 * lost, even when the device lies flat.
 */
internal data class PairingHinge(
  val left: Int,
  val top: Int,
  val right: Int,
  val bottom: Int,
  val vertical: Boolean,
  val separating: Boolean = false,
  val occluding: Boolean = false,
)

/** A rectangle in the pairing content's coordinates. */
internal data class PairingRect(val left: Int, val top: Int, val right: Int, val bottom: Int) {
  val width: Int get() = (right - left).coerceAtLeast(0)
  val height: Int get() = (bottom - top).coerceAtLeast(0)
}

/** One continuous rectangle per viewport: camera preview, instructions, Cancel. */
internal data class PairingLayout(
  val preview: PairingRect,
  val sheet: PairingRect,
  val cancel: PairingRect,
)

/**
 * Places the three pairing viewports clear of a hinge that separates or fully
 * occludes the display, even when it lies flat, keeping one viewport per pane:
 * - tabletop (horizontal hinge): the preview above the crease, the
 *   instructions and Cancel below it;
 * - book (vertical hinge): the preview on the first page and the
 *   instructions plus Cancel on the facing page, following the reading
 *   direction;
 * - a cleared fold or a continuous crease: the existing 2:1 column;
 * - panes too small to split: the 2:1 column stays inside the largest usable
 *   pane, so Cancel never lands under the hinge.
 * Sizes are pixels inside the content box (the window minus system-bar
 * padding). [cancelHeight] is the measured Cancel button.
 */
internal fun pairingLayout(
  width: Int,
  height: Int,
  hinge: PairingHinge?,
  cancelHeight: Int,
  showPreview: Boolean,
  clearance: Int = 0,
  minPane: Int = 0,
  rtl: Boolean = false,
): PairingLayout {
  val w = width.coerceAtLeast(0)
  val h = height.coerceAtLeast(0)
  val cancel = cancelHeight.coerceIn(0, h)
  val gap = clearance.coerceAtLeast(0)
  val min = minPane.coerceAtLeast(0)

  fun column(box: PairingRect): PairingLayout {
    val cancelTop = (box.bottom - cancel).coerceAtLeast(box.top)
    if (!showPreview) {
      return PairingLayout(
        preview = PairingRect(0, 0, 0, 0),
        sheet = PairingRect(box.left, box.top, box.right, cancelTop),
        cancel = PairingRect(box.left, cancelTop, box.right, box.bottom),
      )
    }
    val picture = box.top + (cancelTop - box.top) * 2 / 3
    return PairingLayout(
      preview = PairingRect(box.left, box.top, box.right, picture),
      sheet = PairingRect(box.left, picture, box.right, cancelTop),
      cancel = PairingRect(box.left, cancelTop, box.right, box.bottom),
    )
  }

  fun flat(): PairingLayout = column(PairingRect(0, 0, w, h))

  val fold = hinge?.takeIf { it.separating || it.occluding } ?: return flat()
  if (w < min || h < min) return flat()

  if (!fold.vertical) {
    val top = fold.top.coerceIn(0, h)
    val bottom = fold.bottom.coerceIn(top, h)
    val picture = (top - gap).coerceAtLeast(0)
    if (picture >= min && h - bottom >= cancel + min) {
      return PairingLayout(
        preview = PairingRect(0, 0, w, picture),
        sheet = PairingRect(0, (bottom + gap).coerceAtMost(h - cancel), w, h - cancel),
        cancel = PairingRect(0, h - cancel, w, h),
      )
    }
    val above = PairingRect(0, 0, w, top)
    val below = PairingRect(0, bottom, w, h)
    val pane = if (below.height > above.height) below else above
    return if (pane.height == 0) flat() else column(pane)
  }

  val leftEnd = (fold.left.coerceIn(0, w) - gap).coerceAtLeast(0)
  val rightStart = (fold.right.coerceIn(0, w) + gap).coerceAtMost(w)
  val leftWidth = leftEnd
  val rightWidth = w - rightStart
  val startLeft = !rtl
  val firstLeft = if (startLeft) 0 else rightStart
  val firstRight = if (startLeft) leftEnd else w
  val secondLeft = if (startLeft) rightStart else 0
  val secondRight = if (startLeft) w else leftEnd
  if (firstRight - firstLeft >= min && secondRight - secondLeft >= min) {
    return PairingLayout(
      preview = PairingRect(firstLeft, 0, firstRight, h),
      sheet = PairingRect(secondLeft, 0, secondRight, h - cancel),
      cancel = PairingRect(secondLeft, h - cancel, secondRight, h),
    )
  }
  val useLeft = when {
    leftWidth > rightWidth -> true
    rightWidth > leftWidth -> false
    else -> startLeft
  }
  val page = if (useLeft) PairingRect(0, 0, leftEnd, h) else PairingRect(rightStart, 0, w, h)
  return if (page.width == 0) flat() else column(page)
}
