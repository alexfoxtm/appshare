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

/** One edge's resolved value and the keyboard's own, kept apart. */
export type MirrorInsetPlan = {
  /** The window's safe area: system bars and cutout, never the IME. */
  readonly safeArea: MirrorEdgeInsets;
  /** The IME's edges as reported, kept separate from the safe area. */
  readonly ime: MirrorEdgeInsets;
  /** Where the IME band starts: the window less the bottom edge's largest source. */
  readonly keyboardTop: number;
};

function edge(...sources: Array<number | undefined>): number {
  let max = 0;
  for (const source of sources) {
    if (source !== undefined && Number.isFinite(source)) max = Math.max(max, source);
  }
  return Math.max(0, max);
}

function normalise(source: Partial<MirrorEdgeInsets> | undefined): MirrorEdgeInsets {
  return {
    top: edge(source?.top),
    bottom: edge(source?.bottom),
    left: edge(source?.left),
    right: edge(source?.right),
  };
}

/**
 * The safe area from the bars and the cutout, each edge counted on its own:
 * the cutout never pads the edge opposite the one it sits on.
 */
export function resolveMirrorInsets(sources: MirrorInsetSources): MirrorEdgeInsets {
  const bars = normalise(sources.systemBars);
  const cutout = normalise(sources.displayCutout);
  return {
    top: edge(bars.top, cutout.top),
    bottom: edge(bars.bottom, cutout.bottom),
    left: edge(bars.left, cutout.left),
    right: edge(bars.right, cutout.right),
  };
}

/**
 * The whole plan: the safe area without the IME, the IME on its own, and the
 * keyboard's top edge. The IME only ever raises the bottom, never the top or a
 * side.
 */
export function resolveMirrorInsetPlan(
  sources: MirrorInsetSources & { readonly windowHeight: number },
): MirrorInsetPlan {
  const safeArea = resolveMirrorInsets(sources);
  const ime = normalise(sources.ime);
  return {
    safeArea,
    ime,
    keyboardTop: Math.max(0, sources.windowHeight - edge(safeArea.bottom, ime.bottom)),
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
  return Math.max(0, input.windowHeight - edge(input.safeArea.bottom, input.keyboardHeight));
}

/**
 * The sources the live stage passes to the resolver. A native split report
 * keeps the bars and the cutout apart; without one the merged safe-area hook
 * is the bars, and the cutout is simply not known separately.
 */
export function mirrorInsetSources(input: {
  readonly native?: {
    readonly systemBars: MirrorEdgeInsets;
    readonly displayCutout: MirrorEdgeInsets;
    readonly ime: MirrorEdgeInsets;
    readonly imeVisible: boolean;
  } | null;
  readonly safeArea: MirrorEdgeInsets;
  /** The keyboard hook's accepted height, which may settle before the native one. */
  readonly keyboardHeight: number;
}): MirrorInsetSources {
  const native = input.native ?? null;
  const nativeIme = native !== null && native.imeVisible ? native.ime : null;
  const imeBottom = edge(nativeIme?.bottom, input.keyboardHeight);
  return {
    systemBars: native?.systemBars ?? input.safeArea,
    ...(native !== null ? { displayCutout: native.displayCutout } : {}),
    ime: {
      top: edge(nativeIme?.top),
      right: edge(nativeIme?.right),
      bottom: imeBottom,
      left: edge(nativeIme?.left),
    },
  };
}
