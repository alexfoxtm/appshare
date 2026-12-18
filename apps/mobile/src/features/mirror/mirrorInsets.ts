/**
 * How the Mirror turns the window's separate inset sources into one safe area.
 *
 * The system bars, the display cutout and the IME each keep their own edges: an
 * edge takes the largest source that can occupy it, and a source never pads an
 * edge it does not occupy. A left cutout leaves the right alone, and the
 * keyboard only ever raises the bottom.
 */

export type MirrorEdgeInsets = {
  readonly top: number;
  readonly bottom: number;
  readonly left: number;
  readonly right: number;
};

/** Every edge at zero, for a source the window does not report. */
export const NO_EDGE_INSETS: MirrorEdgeInsets = { top: 0, bottom: 0, left: 0, right: 0 };

/** The separate sources Android reports for one window. */
export type MirrorInsetSources = {
  /** Status bar (top) and navigation bar (bottom, or a side in landscape). */
  readonly systemBars?: Partial<MirrorEdgeInsets> | undefined;
  /** Camera cutout: top, left or right; never the bottom. */
  readonly displayCutout?: Partial<MirrorEdgeInsets> | undefined;
  /** The software keyboard, which owns the bottom edge. */
  readonly ime?: Partial<MirrorEdgeInsets> | undefined;
};

function edge(...sources: Array<number | undefined>): number {
  let max = 0;
  for (const source of sources) {
    if (source !== undefined && Number.isFinite(source)) max = Math.max(max, source);
  }
  return Math.max(0, max);
}

/**
 * One safe area from the separate sources, each edge counted on its own. The
 * IME is not folded into the top, left or right, and the cutout is not folded
 * into the edge opposite the one it sits on.
 */
export function resolveMirrorInsets(sources: MirrorInsetSources): MirrorEdgeInsets {
  const bars = sources.systemBars ?? NO_EDGE_INSETS;
  const cutout = sources.displayCutout ?? NO_EDGE_INSETS;
  const ime = sources.ime ?? NO_EDGE_INSETS;
  return {
    top: edge(bars.top, cutout.top),
    bottom: edge(bars.bottom, cutout.bottom, ime.bottom),
    left: edge(bars.left, cutout.left, ime.left),
    right: edge(bars.right, cutout.right, ime.right),
  };
}

/**
 * Where the IME band starts, measured from the top: the window less the
 * resolved bottom edge. With no IME this is the top of the navigation bar's
 * room, and with one it is the keyboard's top, never lower than either.
 */
export function resolvedKeyboardTop(input: {
  readonly windowHeight: number;
  readonly safeArea: MirrorEdgeInsets;
  readonly keyboardHeight: number;
}): number {
  const bottom = resolveMirrorInsets({
    systemBars: input.safeArea,
    ime: { bottom: input.keyboardHeight },
  }).bottom;
  return Math.max(0, input.windowHeight - bottom);
}
