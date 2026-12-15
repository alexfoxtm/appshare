package expo.modules.appsharemirror

/**
 * Mid-zoom rebase for a pane or picture size change (§5.5): fold, unfold,
 * rotation, Stage Manager, the keyboard, or a Mac-side window resize.
 *
 * The base re-derives on the new size through [MirrorFocalZoom.withViewSize]:
 * the logical gesture zoom is kept exactly — never a jump to 1 from a stale
 * reading — and the offset is held to the new pan limits — never a stale
 * pan. A degenerate zoom sanitises to the floor instead. The floor is the
 * base mode: gesture zoom 1 for Fit, the new cover for Fill, so a Fill
 * drawing never drops under its new cover.
 *
 * The view resolves the §5.5 ordering (fit-first, cover retarget, Fill
 * floor) to a candidate zoom first and finishes through here; an active
 * stroke is cancelled before it, so the stroke's frozen base can never go
 * stale mid-gesture.
 */
internal object MirrorZoomRebase {
  fun rebase(
    zoom: Double,
    pan: MirrorGeometry.Point,
    pane: MirrorGeometry.Size,
    picture: MirrorGeometry.Size,
    floor: Double,
    ceiling: Double,
  ): MirrorGeometry.ZoomStep {
    val safeFloor = if (floor.isFinite() && floor > 0.0) floor else MirrorGeometry.MIN_ZOOM
    val safeCeiling = if (ceiling.isFinite() && ceiling >= safeFloor) ceiling else safeFloor
    val kept = if (zoom.isFinite() && zoom > 0.0) {
      zoom.coerceIn(safeFloor, safeCeiling)
    } else {
      safeFloor
    }
    val safePan = MirrorGeometry.Point(
      if (pan.x.isFinite()) pan.x else 0.0,
      if (pan.y.isFinite()) pan.y else 0.0,
    )
    val baseScale = MirrorGeometry.fitScale(pane, picture)
    val state = MirrorFocalZoom.State(kept, MirrorFocalZoom.Point(safePan.x, safePan.y))
    val ctx = MirrorFocalZoom.Context(
      view = MirrorFocalZoom.Size(pane.width, pane.height),
      content = MirrorFocalZoom.Size(picture.width, picture.height),
      baseScale = baseScale,
      maxScale = safeCeiling,
      minScale = safeFloor,
    )
    val out = MirrorFocalZoom.withViewSize(state, ctx, ctx.view)
    return MirrorGeometry.ZoomStep(out.gestureZoom, MirrorGeometry.Point(out.offset.x, out.offset.y))
  }
}
