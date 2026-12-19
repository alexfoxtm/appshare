/**
 * The iPhone Duo edge rail's shared geometry in the owner's local UIKit points.
 * `resolveDuoRail` is the one resolution every Duo surface uses; callers must not
 * reconstruct padding from panel width minus item width, or add their own right inset.
 * A rail rendered with `keyboardHeight` must pass the same height to `useDuoEdgeRailInset`.
 */

/** The Duo's design column: 56 iOS points. */
export const DUO_RAIL_COLUMN_WIDTH = 56;
export const DUO_RAIL_BUTTON_SIZE = 44;
export const DUO_RAIL_GAP = 4;
export const DUO_RAIL_DIVIDER_WIDTH = 24;
export const DUO_RAIL_DIVIDER_HEIGHT = 1;
/** Hit slop each rail control carries; clearance checks use the hit rectangle. */
export const DUO_RAIL_HIT_SLOP = 2;
export const DUO_RAIL_CORNER_RADIUS = 0;
export const DUO_RAIL_OUTER_MARGIN = 0;
/**
 * The photographed inner display in landscape: 951 x 669 pt with an 84 pt
 * right status band. Only this posture carries the wide capsule band, so only
 * it gets the capsule's optical control center and height estimate.
 */
const DUO_RAIL_INNER_WIDTH = 951;
const DUO_RAIL_INNER_HEIGHT = 669;
const DUO_RAIL_INNER_SAFE_RIGHT = 84;
/** The pictured capsule's optical center: W - 48 pt, not the band midpoint. */
const DUO_RAIL_INNER_CONTROL_OFFSET = 48;
/**
 * The first-hit floor under the inner-landscape status capsule when its state
 * cannot be distinguished. The tallest observed silhouette ends at 214 pt
 * painted; 8 pt of breathing room rounds up to 224 on the 4 pt grid. It is an
 * estimate for missing or incomplete native data, never proof of touch delivery.
 */
export const DUO_RAIL_CAPSULE_FLOOR = 224;
/**
 * The shortest complete capsule frame. A bar limit or region below this is the
 * activity inset or something inside it, not the silhouette's lower edge.
 */
const DUO_RAIL_SHORT_CAPSULE = 116;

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
 * guard; when it is missing, the band reaches the owner's edge and the capsule
 * is cleared from its measured floor instead. Reported limits always win.
 */
export interface DuoRailMetricsInput {
  readonly width: number;
  readonly height: number;
  readonly safeArea: DuoRailInsets;
  readonly rightBarInsets?: DuoRailInsets;
  readonly reservedRegions?: ReadonlyArray<DuoRailRegion>;
}

/** The edge the system's bar sits on. */
export type DuoRailEdge = "left" | "right";

export interface DuoRailInput {
  readonly metrics: DuoRailMetricsInput;
  /** The reported bar edge; defaults to right. */
  readonly edge?: DuoRailEdge;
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

/**
 * The one owner resolution every Duo surface shares: the presentation's own
 * bounds and safe area with the native metrics observed inside them. The
 * observer's bounds never reach the rail - a stage, a sheet or a column may be
 * smaller than the window, but the rail is placed against the owner it fills.
 */
export function resolveDuoRailForOwner(input: {
  readonly metrics: Omit<DuoRailMetricsInput, "width" | "height" | "safeArea"> | null;
  readonly insets: DuoRailInsets;
  readonly owner: { readonly width: number; readonly height: number };
  readonly edge?: DuoRailEdge;
  readonly keyboardTop?: number;
  readonly targetSize?: number;
  readonly footerSize?: number;
  readonly gap?: number;
}): DuoRailLayout {
  return resolveDuoRail({
    metrics: {
      ...input.metrics,
      width: input.owner.width,
      height: input.owner.height,
      safeArea: input.insets,
    },
    ...(input.edge !== undefined ? { edge: input.edge } : {}),
    ...(input.keyboardTop !== undefined ? { keyboardTop: input.keyboardTop } : {}),
    ...(input.targetSize !== undefined ? { targetSize: input.targetSize } : {}),
    ...(input.footerSize !== undefined ? { footerSize: input.footerSize } : {}),
    ...(input.gap !== undefined ? { gap: input.gap } : {}),
  });
}

export interface DuoRailLayout {
  /** The edge the bar sits on. */
  readonly edge: DuoRailEdge;
  /** The band width R: `max(56, leading safe inset)`, bounded to the owner. */
  readonly width: number;
  /** The flush band, or the relocated B-wide panel in the fallback posture. */
  readonly panel: DuoRailRect;
  /** The panel's horizontal axis; anchored surfaces (menus) center on it. */
  readonly axisX: number;
  /** The horizontal center targets, dividers and the pinned foot center on. */
  readonly centerX: number;
  /** Where adjacent content starts on a left bar: the panel's right edge; 0 on the right. */
  readonly contentLeft: number;
  /** Where adjacent content stops on a right bar: `panel.x`; the owner's width on the left. */
  readonly contentRight: number;
  /** How much width adjacent content gives up, measured from its own edge. */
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

/**
 * How far below the top the first rail hit must start under the right status
 * capsule when its state is unknown. Only a band wider than the design column
 * is the inner-landscape status band; a cover, a sheet or an ordinary side
 * inset adds nothing.
 */
export function duoRailCapsuleFloor(safeRight: number): number {
  return clampNonNegative(safeRight) > DUO_RAIL_COLUMN_WIDTH ? DUO_RAIL_CAPSULE_FLOOR : 0;
}

/**
 * The system status block - the Wi-Fi/status pill - in the owner's points:
 * the deepest of the top safe inset, the native bar's top limit and every
 * active occlusion meeting the rail's band, spanning the reported pill or the
 * band. One source for the rail's top offset and its clearance tests.
 */
export function duoStatusPillFrame(input: {
  readonly width: number;
  readonly height: number;
  readonly safeArea: DuoRailInsets;
  readonly rightBarInsets?: DuoRailInsets | undefined;
  readonly reservedRegions?: ReadonlyArray<DuoRailRegion> | undefined;
  readonly edge?: DuoRailEdge;
}): DuoRailRect {
  const width = clampNonNegative(input.width);
  const height = clampNonNegative(input.height);
  const safeArea = normalizeInsets(input.safeArea) ?? ZERO_INSETS;
  const barInsets = normalizeInsets(input.rightBarInsets);
  const edge = input.edge ?? "right";
  const leadingInset = edge === "left" ? safeArea.left : safeArea.right;
  const bandWidth = Math.min(width, duoRailWidth(leadingInset));
  const bandX = edge === "left" ? 0 : width - bandWidth;
  let bottom = Math.max(safeArea.top, barInsets?.top ?? 0);
  // The pill is what the native bar's own top limit accounts for: a block
  // starting below that limit is content, not the status area.
  const topLimit = bottom;
  let pill: DuoRailRegion | null = null;
  for (const region of input.reservedRegions ?? []) {
    if (region.kind !== "occlusion") continue;
    if (region.y > topLimit) continue;
    // A band reaching most of the height is a side panel or the full glass,
    // not the status pill: it never moves the rail's top.
    if (region.height >= height / 2) continue;
    // Only what shares the rail's band can push the rail. A block on the far
    // side is the other surface's status area.
    if (region.x >= bandX + bandWidth || region.x + region.width <= bandX) continue;
    bottom = Math.max(bottom, region.y + region.height);
    if (pill === null || region.y + region.height > pill.y + pill.height) pill = region;
  }
  return {
    x: pill?.x ?? bandX,
    y: 0,
    width: pill?.width ?? bandWidth,
    height: Math.min(height, bottom),
  };
}

/** The pill's lower edge: the rail's top offset, from the one shared frame. */
export function duoStatusBottom(input: {
  readonly width: number;
  readonly height: number;
  readonly safeArea: DuoRailInsets;
  readonly rightBarInsets?: DuoRailInsets | undefined;
  readonly reservedRegions?: ReadonlyArray<DuoRailRegion> | undefined;
  readonly edge?: DuoRailEdge;
}): number {
  return duoStatusPillFrame(input).height;
}

/**
 * True only on the photographed Duo inner display: 951 x 669 pt with an 84 pt
 * right status band. A sheet's own bounds, the folded cover and other devices
 * never match, so the capsule estimate and optical center stay off them.
 */
function isDuoInnerPosture(width: number, height: number, leadingInset: number): boolean {
  return (
    Math.abs(clampNonNegative(width) - DUO_RAIL_INNER_WIDTH) <= 1 &&
    Math.abs(clampNonNegative(height) - DUO_RAIL_INNER_HEIGHT) <= 1 &&
    Math.abs(clampNonNegative(leadingInset) - DUO_RAIL_INNER_SAFE_RIGHT) <= 1
  );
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
    paddingTop: Math.max(
      0,
      Math.max(clampNonNegative(insets.top), duoRailCapsuleFloor(insets.right)) -
        DUO_RAIL_BORDER_WIDTH,
    ),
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
 * Asymmetric horizontal padding that moves the rail's centered column onto
 * `centerX`, the axis the confirmed limits allow, measured from the panel's border.
 * Scrolling content and the pinned foot both use it, so every control shares one
 * axis; without it a clamped target could overrun the native bar's right limit.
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
 * The center a target may use inside one panel: the requested axis, moved only
 * as far as the native horizontal limits require. Null when the whole hit
 * rectangle cannot fit both the panel and the confirmed interval.
 */
function centerInPanel(input: {
  panelX: number;
  panelWidth: number;
  laneSize: number;
  hitSlop: number;
  hitLeft: number;
  hitRight: number;
  axis: number;
}): number | null {
  const half = input.laneSize / 2 + input.hitSlop;
  const visualInset = DUO_RAIL_BORDER_WIDTH + input.laneSize / 2;
  const minCenter = input.panelX + visualInset;
  const maxCenter = input.panelX + input.panelWidth - visualInset;
  if (maxCenter < minCenter) return null;
  const legalMin = input.hitLeft + half;
  const legalMax = input.hitRight - half;
  if (legalMax < legalMin) return null;
  const low = Math.max(minCenter, legalMin);
  const high = Math.min(maxCenter, legalMax);
  if (high < low) return null;
  return Math.min(Math.max(input.axis, low), high);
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
 * One resolution for panel, viewport, content reservation and anchors: the
 * flush right band, with the native bar's limits and reserved frames deciding
 * which targets fit inside it. A band that cannot host a target falls back to
 * one B-wide panel against the usable edge rather than a second rail.
 */
/**
 * A relocated panel grown to the owner's edge so no strip of the content shows
 * between it and the hardware. It stays put when a reserved frame lies in the
 * span it would cover, so it never paints across a hinge or division.
 */
function extendToEdge(
  panel: DuoRailRect,
  edge: DuoRailEdge,
  ownerWidth: number,
  regions: ReadonlyArray<DuoRailRegion>,
): DuoRailRect {
  const from = edge === "left" ? 0 : panel.x + panel.width;
  const to = edge === "left" ? panel.x : ownerWidth;
  if (to - from <= 0) return panel;
  // Only a division (hinge or split) stops the panel. An occlusion such as the
  // status capsule sits over content and must not keep the panel off the edge.
  if (
    regions.some(
      (region) => region.kind === "division" && region.x < to && region.x + region.width > from,
    )
  ) {
    return panel;
  }
  return edge === "left"
    ? { ...panel, x: 0, width: panel.x + panel.width }
    : { ...panel, width: ownerWidth - panel.x };
}

export function resolveDuoRail(input: DuoRailInput): DuoRailLayout {
  const width = clampNonNegative(input.metrics.width);
  const height = clampNonNegative(input.metrics.height);
  const edge = input.edge ?? "right";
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

  const leadingInset = edge === "left" ? safeArea.left : safeArea.right;
  const bandWidth = Math.min(width, duoRailWidth(leadingInset));
  const bandX = edge === "left" ? 0 : width - bandWidth;

  // The photographed inner posture is the only one with the wide capsule band:
  // there the controls sit on the capsule's optical center, while every other
  // owner keeps the band midpoint. The optical offset is mirrored with the edge.
  const innerPosture = isDuoInnerPosture(width, height, leadingInset);
  const bandAxis = innerPosture
    ? edge === "left"
      ? Math.min(width, DUO_RAIL_INNER_CONTROL_OFFSET)
      : Math.max(0, width - DUO_RAIL_INNER_CONTROL_OFFSET)
    : bandX + bandWidth / 2;

  // The native bar's horizontal limits are authoritative when it reports
  // them. Without a report the right band is the owner's edge: the status
  // capsule is a top exclusion, not a full-height one.
  const barLeft = barInsets ? Math.min(width, barInsets.left) : 0;
  const barRight = barInsets ? Math.max(0, width - barInsets.right) : width;
  const hitLeft = Math.min(barLeft, barRight);
  const hitRight = barRight;

  // UIKit's own bar limit and the top safe inset bound the lane; the pill is a
  // per-lane exclusion below, so a target relocated out of its band keeps the top.
  const nativeTop = Math.min(height, Math.max(safeArea.top, barInsets?.top ?? 0));
  const statusTop = (center: number): number => {
    const half = laneSize / 2 + hitSlop;
    const laneStart = center - half;
    const laneEnd = center + half;
    const laneOutsideBand = edge === "left" ? laneStart >= bandX + bandWidth : laneEnd <= bandX;

    // Only an occlusion touching the top inset can measure the pill.
    // Divisions and detached obstacles leave usable intervals above them.
    const measured = regions.reduce(
      (top, region) =>
        region.kind === "occlusion" &&
        region.y <= nativeTop &&
        region.x < laneEnd &&
        region.x + region.width > laneStart
          ? Math.max(top, region.y + region.height)
          : top,
      nativeTop,
    );
    // The floor is the inner-landscape estimate for a capsule whose state is
    // unknown; a lane beside the band, a cover, a sheet or a book page uses
    // exactly what it measured.
    return innerPosture && !laneOutsideBand && measured < DUO_RAIL_SHORT_CAPSULE
      ? DUO_RAIL_CAPSULE_FLOOR
      : measured;
  };
  const topLimit = statusTop(bandAxis);
  const bottomLimit = Math.max(
    0,
    Math.min(height - safeArea.bottom, height - (barInsets?.bottom ?? 0), keyboardTop ?? height),
  );

  const candidates: Candidate[] = [];
  if (bandWidth > 0) candidates.push({ x: bandX, width: bandWidth, band: true });
  const relocateWidth = Math.min(DUO_RAIL_COLUMN_WIDTH, width);
  const relocateX = (x: number) => Math.max(0, Math.min(x, width - relocateWidth));
  const relocateXs: number[] = [];
  const pushRelocate = (x: number) => {
    const clamped = relocateX(x);
    if (!relocateXs.includes(clamped)) relocateXs.push(clamped);
  };
  if (edge === "left") {
    pushRelocate(bandX + bandWidth);
    pushRelocate(hitLeft);
    pushRelocate(hitRight - relocateWidth);
    for (const region of regions) {
      pushRelocate(region.x + region.width);
      pushRelocate(region.x - relocateWidth);
    }
    pushRelocate(width - relocateWidth);
  } else {
    pushRelocate(bandX - relocateWidth);
    pushRelocate(hitRight - relocateWidth);
    pushRelocate(hitLeft);
    for (const region of regions) {
      pushRelocate(region.x - relocateWidth);
      pushRelocate(region.x + region.width);
    }
    pushRelocate(0);
  }
  // Toward the band first: a fallback stays as close to it as the blockers allow.
  for (const x of relocateXs.sort((a, b) => (edge === "left" ? a - b : b - a))) {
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
      axis: candidate.band ? bandAxis : candidate.x + candidate.width / 2,
    });
    if (center === null) continue;
    const panel: DuoRailRect = { x: candidate.x, y: 0, width: candidate.width, height };
    const attempt = attemptLane({
      regions,
      center,
      laneSize,
      hitSlop,
      topLimit: statusTop(center),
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
  // confirmed inward limit when the native bar reports one, else the band's
  // inner edge.
  const usableInward = barInsets
    ? edge === "left"
      ? hitLeft
      : hitRight
    : edge === "left"
      ? bandX + bandWidth
      : bandX;
  const fallbackPanel: DuoRailRect = {
    x: edge === "left" ? relocateX(usableInward) : relocateX(usableInward - relocateWidth),
    y: 0,
    width: relocateWidth,
    height,
  };
  const placed: DuoRailRect = resolved?.panel ?? fallbackPanel;
  const center =
    resolved?.center ??
    Math.min(Math.max(placed.x + placed.width / 2, hitLeft), Math.max(hitLeft, hitRight));
  // The controls may sit inward of the system's band, but the panel never
  // leaves a gap to the hardware edge: it paints on to the owner's edge, and
  // the lane padding keeps the controls on their confirmed axis.
  const panel = extendToEdge(placed, edge, width, regions);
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
    edge,
    width: bandWidth,
    panel,
    axisX: placed.x + placed.width / 2,
    centerX: center,
    contentLeft: edge === "left" ? panel.x + panel.width : 0,
    contentRight: edge === "left" ? width : panel.x,
    contentReservation: edge === "left" ? panel.x + panel.width : Math.max(0, width - panel.x),
    viewport,
    scroller,
    first,
    footer,
    footerInScroll,
    fallback: resolved === null || !resolved.band,
  };
}

/**
 * The two native groups that share a Duo edge column: the screen's toolbar
 * items and the home tab rail below them. The toolbar packs under the status
 * pill - a trailing flexible spacer keeps it there - and the tab rail stays
 * pinned above the safe floor, so the two never intersect.
 */
export interface DuoRailColumn {
  /** The toolbar's targets, packed under the status pill. */
  readonly toolbar: DuoRailRect;
  /** The tab rail, pinned above the safe floor. */
  readonly tabRail: DuoRailRect;
  /** How many toolbar targets fit above the tab rail. */
  readonly toolbarFit: number;
  /** True when every requested toolbar target fits. */
  readonly fits: boolean;
}

/**
 * The edge column's two native groups in the owner's points. The toolbar
 * packs under the status pill and grows down by whole targets at the
 * system's pitch; the tab rail keeps the design column's gap and owns the
 * foot above the safe floor.
 */
export function duoRailColumn(input: {
  readonly owner: { readonly width: number; readonly height: number };
  readonly safeArea: DuoRailInsets;
  readonly rightBarInsets?: DuoRailInsets;
  readonly reservedRegions?: ReadonlyArray<DuoRailRegion>;
  readonly edge?: DuoRailEdge;
  /** Toolbar targets requested above the tab rail. */
  readonly toolbarCount: number;
  /** Tab rail targets pinned at the foot. */
  readonly tabCount: number;
  readonly targetSize?: number;
  /** Pitch between toolbar targets: the target plus the system's gap. */
  readonly gap?: number;
}): DuoRailColumn {
  const ownerWidth = clampNonNegative(input.owner.width);
  const ownerHeight = clampNonNegative(input.owner.height);
  const safeArea = normalizeInsets(input.safeArea) ?? ZERO_INSETS;
  const edge = input.edge ?? "right";
  const target = clampNonNegative(input.targetSize ?? DUO_RAIL_BUTTON_SIZE);
  const gap = clampNonNegative(input.gap ?? DUO_RAIL_GAP);
  const toolbarCount = Math.max(0, Math.floor(input.toolbarCount));
  const tabCount = Math.max(0, Math.floor(input.tabCount));
  const width = Math.min(
    ownerWidth,
    duoRailWidth(edge === "left" ? safeArea.left : safeArea.right),
  );
  const x = edge === "left" ? 0 : ownerWidth - width;
  // A group's span: whole targets and the gaps between them, never a sliver.
  const span = (count: number, between: number) =>
    count === 0 ? 0 : count * target + (count - 1) * between;
  const leadingInset = edge === "left" ? safeArea.left : safeArea.right;
  const top = Math.min(
    ownerHeight,
    // The status block's reported frame, or the first-hit floor under the
    // capsule when its state is unknown - the same top the resolver uses.
    Math.max(
      duoStatusBottom({
        width: ownerWidth,
        height: ownerHeight,
        safeArea,
        rightBarInsets: input.rightBarInsets,
        reservedRegions: input.reservedRegions,
        edge,
      }),
      duoRailCapsuleFloor(leadingInset),
    ) + gap,
  );
  // The tab rail is the design column's group: its own gap and one gap of
  // padding around it.
  const tabHeight = tabCount === 0 ? 0 : span(tabCount, DUO_RAIL_GAP) + DUO_RAIL_GAP * 2;
  const tabRail: DuoRailRect = {
    x,
    y: Math.max(0, ownerHeight - safeArea.bottom - tabHeight),
    width,
    height: tabHeight,
  };
  const room = Math.max(0, tabRail.y - top);
  const toolbarFit =
    target <= 0 ? toolbarCount : Math.min(toolbarCount, Math.floor((room + gap) / (target + gap)));
  return {
    toolbar: { x, y: top, width, height: span(toolbarFit, gap) },
    tabRail,
    toolbarFit,
    fits: toolbarFit >= toolbarCount,
  };
}
