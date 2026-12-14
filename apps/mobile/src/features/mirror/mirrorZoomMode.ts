/**
 * The one selected state of the Mirror zoom switch.
 *
 * The switch has exactly two options and never none: Fill once the picture
 * covers the pane (no letterbox band left), Fit while any band remains. At
 * zoom 1 the picture is whole even when a same-shape pane makes cover and fit
 * equal, so Fit wins the tie; a cover below 1 is not a real cover.
 */

export type MirrorZoomMode = "fit" | "fill";

export function zoomSwitchMode(viewport: {
  readonly zoom: number;
  readonly coverZoom: number;
}): MirrorZoomMode {
  const zoom = Number.isFinite(viewport.zoom) ? viewport.zoom : 1;
  const cover = Number.isFinite(viewport.coverZoom) ? Math.max(1, viewport.coverZoom) : 1;
  return zoom > 1 && zoom >= cover ? "fill" : "fit";
}
