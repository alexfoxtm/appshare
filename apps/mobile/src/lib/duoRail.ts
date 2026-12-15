/**
 * The iPhone Duo edge rail's shared geometry in the owner's local UIKit points.
 *
 * `resolveDuoRail` is the one resolution every Duo surface uses:
 * - `panel` is the flush right band `[W - R, W] x [0, H]`, where
 *   `R = max(56, safeArea.right)`.
 * - `viewport` is the confirmed control interval inside that band, in hit-frame
 *   coordinates. It comes from the local safe area, the optional native
 *   `rightBarInsets` and the active reserved regions; no capsule height,
 *   posture or pill row is assumed.
 * - `contentRight` is where adjacent content stops and `contentReservation` is
 *   the width it gives up.
 * - `first` and `footer` are the anchor frames for the top scrolling target and
 *   for the pinned foot target.
 *
 * `rightBarInsets` bounds the whole hit rectangle, not just its center: the
 * horizontal limits are `[left, W - right]` and the vertical limits are
 * `[top, H - bottom]`. A target is only ever placed inside that confirmed space.
 *
 * The vertical viewport depends on the keyboard, so an owner that renders a
 * rail with `keyboardHeight` must pass the same height to the content hook
 * (`useDuoEdgeRailInset`) as well: otherwise the reserved column and the rail
 * disagree while the IME is up. The hook and the rail both resolve here.
 *
 * Mirror passes its stage metrics into this resolver and reads the result:
 * `panel.x` ends the picture, banner and key strip, `axisX` anchors the menus,
 * and `viewport`/`scroller` place its slots. Callers must not reconstruct
 * padding from panel width minus item width, and must not add a second right
 * inset of their own.
 */

/** The Duo's design column: 56 iOS points. */
export const DUO_RAIL_COLUMN_WIDTH = 56;
export const DUO_RAIL_BUTTON_SIZE = 44;
export const DUO_RAIL_TERMINAL_BUTTON_SIZE = 48;
export const DUO_RAIL_GAP = 4;
export const DUO_RAIL_DIVIDER_WIDTH = 24;
export const DUO_RAIL_DIVIDER_HEIGHT = 1;
/** Hit slop each rail control carries; clearance checks use the hit rectangle. */
export const DUO_RAIL_HIT_SLOP = 2;
export const DUO_RAIL_CORNER_RADIUS = 0;
export const DUO_RAIL_OUTER_MARGIN = 0;

/** @deprecated The rail derives its top from the safe area and bar geometry. */
export const DUO_RAIL_STATUS_PILL_HEIGHT = 32;
/** @deprecated The rail derives its top from the safe area and bar geometry. */
export const DUO_RAIL_TOP_CLEARANCE = 8;
/** @deprecated The rail derives its bottom from the safe area and the keyboard. */
export const DUO_RAIL_BOTTOM_CLEARANCE = 8;
/** @deprecated Sheets share the presentation's own safe area and bar geometry. */
export const DUO_RAIL_SHEET_TOP_CLEARANCE = 8;

// Keep the same border box on every edge to center the controls, but paint
// only the divider against the content. The outer edges meet the window.
export const DUO_RAIL_CLASS_NAME = "border border-transparent border-l-border";
const DUO_RAIL_BORDER_WIDTH = 1;

/** A rectangle in the owner's local points. */
export interface DuoRailRect {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

/** Same shape as the owner's safe area. */
export interface DuoRailInsets {
  readonly top: number;
  readonly right: number;
  readonly bottom: number;
  readonly left: number;
}

/** An active reserved frame, as the native layout observer reports it. */
export interface DuoRailRegion extends DuoRailRect {
  readonly kind: "division" | "occlusion";
}

/**
 * The metrics the rail needs. `rightBarInsets` is the optional result of
 * `UIView.edgeInsets(for: .bar(onEdge: .right, extent: R))` under the iOS 27.1
 * guard; without it the side band is only used for the panel, never for taps.
 */
export interface DuoRailMetricsInput {
  readonly width: number;
  readonly height: number;
  readonly safeArea: DuoRailInsets;
  readonly rightBarInsets?: DuoRailInsets;
  readonly reservedRegions?: ReadonlyArray<DuoRailRegion>;
}

export interface DuoRailInput {
  readonly metrics: DuoRailMetricsInput;
  /** Keyboard top in owner coordinates; omit or 0 when the keyboard is hidden. */
  readonly keyboardTop?: number;
  /** Visual size of the scrolling targets: 44 standard, 48 Terminal. */
  readonly targetSize?: number;
  /** Visual size of the pinned footer target. Omit when no footer renders. */
  readonly footerSize?: number;
  /** Vertical gap between the scrolling group and the pinned footer. */
  readonly gap?: number;
  /** Hit slop around a target; defaults to `DUO_RAIL_HIT_SLOP`. */
  readonly hitSlop?: number;
}

export interface DuoRailLayout {
  /** The band width R: `max(56, safeArea.right)`, bounded to the owner. */
  readonly width: number;
  /** The flush right band, or the relocated B-wide panel in the fallback posture. */
  readonly panel: DuoRailRect;
  /** The panel's horizontal axis; anchored surfaces (menus) center on it. */
  readonly axisX: number;
  /** The horizontal center targets, dividers and the pinned foot center on. */
  readonly centerX: number;
  /** Where adjacent content stops: `panel.x`. */
  readonly contentRight: number;
  /** How much width adjacent content gives up: `width - panel.x`. */
  readonly contentReservation: number;
  /** The confirmed control interval, in hit-frame coordinates. */
  readonly viewport: DuoRailRect;
  /** The scrolling part of the viewport above the pinned footer. */
  readonly scroller: DuoRailRect;
  /** The first scrolling target, centered at `centerX`. */
  readonly first: DuoRailRect;
  /** The pinned footer target, or null when it scrolls with the content. */
  readonly footer: DuoRailRect | null;
  /** True when the footer must join the accessible scroll order. */
  readonly footerInScroll: boolean;
  /** True when the band could not be confirmed and the panel moved left of it. */
  readonly fallback: boolean;
}

const ZERO_INSETS: DuoRailInsets = { top: 0, right: 0, bottom: 0, left: 0 };

function clampNonNegative(value: number): number {
  return Number.isFinite(value) ? Math.max(0, value) : 0;
}

function normalizeInsets(insets: DuoRailInsets | undefined): DuoRailInsets | undefined {
  if (!insets) return undefined;
  return {
    top: clampNonNegative(insets.top),
    right: clampNonNegative(insets.right),
    bottom: clampNonNegative(insets.bottom),
    left: clampNonNegative(insets.left),
  };
}

/**
 * The band width: the design column, or the right safe inset when the system
 * capsule reserves more. Never the sum of the two.
 */
export function duoRailWidth(safeRight: number): number {
  return Math.max(DUO_RAIL_COLUMN_WIDTH, clampNonNegative(safeRight));
}

/** The panel's left edge, which is also where adjacent content stops. */
export function duoRailColumnX(width: number, safeRight: number): number {
  const owner = clampNonNegative(width);
  return Math.max(0, owner - Math.min(owner, duoRailWidth(safeRight)));
}

/** The centered control axis inside a right band: `W - R / 2`. */
export function duoRailAxisX(width: number, safeRight: number): number {
  const owner = clampNonNegative(width);
  return owner - Math.min(owner, duoRailWidth(safeRight)) / 2;
}

/** The top of the control column: the owner's safe top, nothing added. */
export function duoRailItemsTop(safeTop: number): number {
  return clampNonNegative(safeTop);
}

/** The bottom of the control column: the safe floor or the keyboard, nothing added. */
export function duoRailBottomInset(safeBottom: number, keyboardHeight = 0): number {
  return Math.max(clampNonNegative(safeBottom), clampNonNegative(keyboardHeight));
}

/**
 * @deprecated Prefer `resolveDuoRail` + `duoRailPanelStyle`, which know the
 * owner height, the bar limits and the reserved regions. Kept for call sites
 * that only have insets.
 */
export function duoRailSurfaceStyle(insets: { top: number; right: number; bottom: number }) {
  return {
    position: "absolute",
    top: DUO_RAIL_OUTER_MARGIN,
    right: DUO_RAIL_OUTER_MARGIN,
    bottom: DUO_RAIL_OUTER_MARGIN,
    width: duoRailWidth(insets.right),
    borderRadius: DUO_RAIL_CORNER_RADIUS,
    paddingTop: Math.max(0, clampNonNegative(insets.top) - DUO_RAIL_BORDER_WIDTH),
    paddingBottom: Math.max(0, clampNonNegative(insets.bottom) - DUO_RAIL_BORDER_WIDTH),
    paddingRight: 0,
  } as const;
}

/** The rail shell's box for a resolved layout. */
export function duoRailPanelStyle(layout: DuoRailLayout) {
  const bottom = layout.panel.height - layout.viewport.y - layout.viewport.height;
  return {
    position: "absolute",
    top: DUO_RAIL_OUTER_MARGIN,
    left: layout.panel.x,
    width: layout.panel.width,
    height: layout.panel.height,
    borderRadius: DUO_RAIL_CORNER_RADIUS,
    paddingTop: Math.max(0, layout.viewport.y - DUO_RAIL_BORDER_WIDTH),
    paddingBottom: Math.max(0, bottom - DUO_RAIL_BORDER_WIDTH),
    paddingRight: 0,
  } as const;
}

/**
 * The asymmetric horizontal padding that moves the rail's centered column from
 * the panel's axis onto `centerX`, the axis the confirmed limits allow. The
 * panel's border sits inside its box, so the lane is measured from the border.
 * Both the scrolling content and the pinned foot use it, so every control
 * shares one rendered axis; without it a clamped target would still draw on
 * the panel's axis and could overrun the native bar's right limit.
 */
export function duoRailLanePadding(layout: DuoRailLayout): {
  readonly paddingLeft: number;
  readonly paddingRight: number;
} {
  const innerWidth = Math.max(0, layout.panel.width - DUO_RAIL_BORDER_WIDTH * 2);
  const center = Math.min(
    innerWidth,
    Math.max(0, layout.centerX - layout.panel.x - DUO_RAIL_BORDER_WIDTH),
  );
  if (center <= innerWidth / 2) {
    return { paddingLeft: 0, paddingRight: innerWidth - center * 2 };
  }
  return { paddingLeft: center * 2 - innerWidth, paddingRight: 0 };
}

interface Interval {
  start: number;
  end: number;
}

function clipRegion(region: DuoRailRegion, width: number, height: number): DuoRailRegion | null {
  const x = Math.max(0, Math.min(width, region.x));
  const y = Math.max(0, Math.min(height, region.y));
  const endX = Math.max(0, Math.min(width, region.x + region.width));
  const endY = Math.max(0, Math.min(height, region.y + region.height));
  if (endX <= x || endY <= y) return null;
  return { kind: region.kind, x, y, width: endX - x, height: endY - y };
}

function mergeIntervals(intervals: ReadonlyArray<Interval>): Interval[] {
  const sorted = [...intervals].sort((a, b) => a.start - b.start || a.end - b.end);
  const merged: Interval[] = [];
  for (const interval of sorted) {
    const last = merged[merged.length - 1];
    if (last && interval.start <= last.end) last.end = Math.max(last.end, interval.end);
    else merged.push({ ...interval });
  }
  return merged;
}

function freeIntervals(from: number, to: number, blocks: ReadonlyArray<Interval>): Interval[] {
  if (to <= from) return [];
  let cursor = from;
  const free: Interval[] = [];
  for (const block of mergeIntervals(blocks)) {
    const start = Math.max(from, block.start);
    const end = Math.min(to, block.end);
    if (end <= start) continue;
    if (start > cursor) free.push({ start: cursor, end: start });
    cursor = Math.max(cursor, end);
    if (cursor >= to) break;
  }
  if (cursor < to) free.push({ start: cursor, end: to });
  return free;
}

/** Largest interval that fits `required`, preferring the bottommost on ties. */
function pickInterval(intervals: ReadonlyArray<Interval>, required: number): Interval | null {
  let best: Interval | null = null;
  for (const interval of intervals) {
    const height = interval.end - interval.start;
    if (height < required) continue;
    if (
      best === null ||
      height > best.end - best.start ||
      (height === best.end - best.start && interval.start > best.start)
    ) {
      best = interval;
    }
  }
  return best;
}

interface Attempt {
  readonly chosen: Interval | null;
  readonly footerInScroll: boolean;
}

/**
 * The center a target may use inside one panel: the panel's own axis, moved
 * only as far as the native horizontal limits require. Null when the whole hit
 * rectangle cannot fit both the panel and the confirmed interval.
 */
function centerInPanel(input: {
  panelX: number;
  panelWidth: number;
  laneSize: number;
  hitSlop: number;
  hitLeft: number;
  hitRight: number;
}): number | null {
  const half = input.laneSize / 2 + input.hitSlop;
  const minCenter = input.panelX + input.laneSize / 2;
  const maxCenter = input.panelX + input.panelWidth - input.laneSize / 2;
  if (maxCenter < minCenter) return null;
  const legalMin = input.hitLeft + half;
  const legalMax = input.hitRight - half;
  if (legalMax < legalMin) return null;
  const low = Math.max(minCenter, legalMin);
  const high = Math.min(maxCenter, legalMax);
  if (high < low) return null;
  const axis = input.panelX + input.panelWidth / 2;
  return Math.min(Math.max(axis, low), high);
}

/**
 * Free vertical intervals for one lane. A target is only accepted when the
 * complete hit rectangle fits: a sliver of viewport never hosts a control.
 */
function attemptLane(input: {
  regions: ReadonlyArray<DuoRailRegion>;
  center: number;
  laneSize: number;
  hitSlop: number;
  topLimit: number;
  bottomLimit: number;
  targetHit: number;
  footerHit: number;
  hasFooter: boolean;
  gap: number;
}): Attempt {
  const half = input.laneSize / 2 + input.hitSlop;
  const laneStart = input.center - half;
  const laneEnd = input.center + half;
  const blocks: Interval[] = [];
  for (const region of input.regions) {
    if (region.x >= laneEnd || region.x + region.width <= laneStart) continue;
    blocks.push({ start: region.y, end: region.y + region.height });
  }
  const free = freeIntervals(input.topLimit, input.bottomLimit, blocks);
  if (input.hasFooter) {
    const both = pickInterval(free, input.targetHit + input.gap + input.footerHit);
    if (both) return { chosen: both, footerInScroll: false };
  }
  const one = pickInterval(free, input.targetHit);
  if (one) return { chosen: one, footerInScroll: input.hasFooter };
  return { chosen: null, footerInScroll: input.hasFooter };
}

interface Candidate {
  readonly x: number;
  readonly width: number;
  readonly band: boolean;
}

/**
 * One resolution for panel, viewport, content reservation and anchors.
 *
 * The side band is only reclaimed for controls when native bar geometry or a
 * localized occlusion establishes usable space. When that is pending,
 * contradictory or the band is fully excluded, the controls move into one
 * B-wide panel against the usable edge and the system keeps the band. A
 * candidate that cannot host a complete target is rejected and the search
 * continues farther left; a partial viewport is never accepted.
 */
export function resolveDuoRail(input: DuoRailInput): DuoRailLayout {
  const width = clampNonNegative(input.metrics.width);
  const height = clampNonNegative(input.metrics.height);
  const safeArea = normalizeInsets(input.metrics.safeArea) ?? ZERO_INSETS;
  const barInsets = normalizeInsets(input.metrics.rightBarInsets);
  const hitSlop = clampNonNegative(input.hitSlop ?? DUO_RAIL_HIT_SLOP);
  const targetSize = clampNonNegative(input.targetSize ?? DUO_RAIL_BUTTON_SIZE);
  const hasFooter = input.footerSize !== undefined;
  const footerSize = clampNonNegative(input.footerSize ?? targetSize);
  const gap = clampNonNegative(input.gap ?? DUO_RAIL_GAP);
  const keyboardTop =
    input.keyboardTop !== undefined && input.keyboardTop > 0
      ? Math.min(height, input.keyboardTop)
      : undefined;
  const targetHit = targetSize + hitSlop * 2;
  const footerHit = footerSize + hitSlop * 2;
  const laneSize = Math.max(targetSize, hasFooter ? footerSize : 0);

  const regions = (input.metrics.reservedRegions ?? [])
    .map((region) => clipRegion(region, width, height))
    .filter((region): region is DuoRailRegion => region !== null);

  const bandWidth = Math.min(width, duoRailWidth(safeArea.right));
  const bandX = width - bandWidth;
  const hasBand = safeArea.right > 0;
  const localized =
    barInsets !== undefined ||
    regions.some(
      (region) =>
        region.kind === "occlusion" && region.x + region.width > bandX && region.x < width,
    );
  const reclaimBand = !hasBand || localized;

  // The native bar's horizontal limits. The whole hit rectangle stays inside
  // them; when they contradict each other the right edge is the only evidence.
  // Without bar geometry the system's right band is unconfirmed for taps, so
  // the limit is its left edge unless a localized occlusion already reclaimed
  // it. Otherwise the rightmost candidate would place a target inside it.
  const barLeft = barInsets ? Math.min(width, barInsets.left) : 0;
  const barRight = barInsets ? Math.max(0, width - barInsets.right) : width;
  const hitLeft = Math.min(barLeft, barRight);
  const hitRight = reclaimBand ? barRight : Math.max(0, width - safeArea.right);

  const topLimit = Math.min(height, Math.max(safeArea.top, barInsets?.top ?? 0));
  const bottomLimit = Math.max(
    0,
    Math.min(height - safeArea.bottom, height - (barInsets?.bottom ?? 0), keyboardTop ?? height),
  );

  const candidates: Candidate[] = [];
  if (reclaimBand && bandWidth > 0) candidates.push({ x: bandX, width: bandWidth, band: true });
  const relocateWidth = Math.min(DUO_RAIL_COLUMN_WIDTH, width);
  const relocateX = (x: number) => Math.max(0, Math.min(x, width - relocateWidth));
  const relocateXs = new Set<number>();
  relocateXs.add(relocateX(bandX - relocateWidth));
  relocateXs.add(relocateX(hitRight - relocateWidth));
  relocateXs.add(relocateX(hitLeft));
  for (const region of regions) {
    relocateXs.add(relocateX(region.x - relocateWidth));
    relocateXs.add(relocateX(region.x + region.width));
  }
  relocateXs.add(relocateX(0));
  for (const x of [...relocateXs].sort((a, b) => b - a)) {
    if (candidates.some((candidate) => candidate.x === x && candidate.width === relocateWidth)) {
      continue;
    }
    candidates.push({ x, width: relocateWidth, band: false });
  }

  let resolved: {
    panel: DuoRailRect;
    center: number;
    attempt: Attempt;
    band: boolean;
  } | null = null;
  for (const candidate of candidates) {
    const center = centerInPanel({
      panelX: candidate.x,
      panelWidth: candidate.width,
      laneSize,
      hitSlop,
      hitLeft,
      hitRight,
    });
    if (center === null) continue;
    const panel: DuoRailRect = { x: candidate.x, y: 0, width: candidate.width, height };
    const attempt = attemptLane({
      regions,
      center,
      laneSize,
      hitSlop,
      topLimit,
      bottomLimit,
      targetHit,
      footerHit,
      hasFooter,
      gap,
    });
    if (attempt.chosen) {
      resolved = { panel, center, attempt, band: candidate.band };
      break;
    }
  }

  // A band that could not host a target is never the fallback. The system keeps
  // its band and the design column sits against the usable edge instead: the
  // confirmed right limit when the native bar reports one, else the band's left.
  const usableRight = barInsets ? hitRight : bandX;
  const fallbackPanel: DuoRailRect = {
    x: relocateX(usableRight - relocateWidth),
    y: 0,
    width: relocateWidth,
    height,
  };
  const panel: DuoRailRect = resolved?.panel ?? fallbackPanel;
  const center =
    resolved?.center ??
    Math.min(Math.max(panel.x + panel.width / 2, hitLeft), Math.max(hitLeft, hitRight));
  const chosen = resolved?.attempt.chosen ?? null;
  const footerInScroll = resolved?.attempt.footerInScroll ?? hasFooter;

  const viewport: DuoRailRect = {
    x: panel.x,
    y: chosen ? chosen.start : topLimit,
    width: panel.width,
    height: chosen ? chosen.end - chosen.start : Math.max(0, bottomLimit - topLimit),
  };
  const first: DuoRailRect = {
    x: center - targetSize / 2,
    y: (chosen ? chosen.start : topLimit) + (chosen ? hitSlop : 0),
    width: targetSize,
    height: chosen ? targetSize : 0,
  };
  const footer: DuoRailRect | null =
    hasFooter && chosen && !footerInScroll
      ? {
          x: center - footerSize / 2,
          y: chosen.end - hitSlop - footerSize,
          width: footerSize,
          height: footerSize,
        }
      : null;
  const scrollerEnd = footer ? footer.y - gap : chosen ? chosen.end : viewport.y;
  const scroller: DuoRailRect = {
    x: panel.x,
    y: chosen ? chosen.start : viewport.y,
    width: panel.width,
    height: Math.max(0, scrollerEnd - (chosen ? chosen.start : viewport.y)),
  };

  return {
    width: bandWidth,
    panel,
    axisX: panel.x + panel.width / 2,
    centerX: center,
    contentRight: panel.x,
    contentReservation: Math.max(0, width - panel.x),
    viewport,
    scroller,
    first,
    footer,
    footerInScroll,
    fallback: resolved === null || !resolved.band,
  };
}
