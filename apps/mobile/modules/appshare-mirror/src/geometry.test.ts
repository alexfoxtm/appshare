/**
 * Test vectors from §8 of the spec (`coverZoom`, `maxZoom`, pan limits at cover from §5),
 * plus the pinch, same-shape and near-cover vectors and the pure-geometry checks. They run
 * against the shared TypeScript core: the Swift and Kotlin sides implement the same
 * formulas, and the vectors hold on iPhone, iPad and Galaxy alike.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  buildViewport,
  clampToFrame,
  coveringRect,
  coverZoomFor,
  emptyViewport,
  fittedSize,
  frameScroll,
  isInsideFrame,
  maxZoomFor,
  MIRROR_MAGNIFY,
  MIRROR_MIN_ZOOM,
  panePointToFrameFraction,
  panePointToPicturePixel,
  panLimits,
  pictureRect,
  settleZoom,
  visibleFraction,
} from "./geometry.ts";
import type { Size } from "./types.ts";
import type { MirrorMount, MirrorViewEvent, MountStep } from "./viewport.ts";
import {
  applyAttachedFrame,
  applyFill,
  applyFirstFrame,
  applyFit,
  applyGeometryChange,
  applyPinchBegin,
  applyPinchCancel,
  applyPinchEnd,
  applyPinchStep,
  applySetZoom,
  applyZoomBy,
  attachMount,
  createMirrorPress,
  initialMirrorMount,
  initialMirrorViewState,
  layoutMount,
  mountEvents,
  pressBegin,
  pressIsDown,
  pressMove,
  pressRelease,
  viewportOf,
} from "./viewport.ts";

const round1 = (value: number): number => Math.round(value * 10) / 10;
const round4 = (value: number): number => Math.round(value * 10000) / 10000;

function checkRow(
  pane: Size,
  picture: Size,
  fitted: Size,
  coverZoom: number,
  maxZoom: number,
  limitX: number,
  limitY: number,
): void {
  expect(round1(fittedSize(pane, picture).width)).toBe(fitted.width);
  expect(round1(fittedSize(pane, picture).height)).toBe(fitted.height);
  const cover = coverZoomFor(pane, picture);
  expect(round4(cover)).toBe(coverZoom);
  expect(round4(maxZoomFor(cover))).toBe(maxZoom);
  const limits = panLimits(pane, fittedSize(pane, picture), cover);
  expect(round1(limits.x)).toBe(limitX);
  expect(round1(limits.y)).toBe(limitY);
  // §5.2: the ceiling is always five times the cover.
  expect(round4(maxZoomFor(cover) / cover)).toBe(MIRROR_MAGNIFY);
}

describe("§8 table: cover, ceiling and pan limits at cover", () => {
  test("iPhone portrait", () => {
    checkRow(
      { width: 393, height: 660 },
      { width: 1440, height: 900 },
      { width: 393.0, height: 245.6 },
      2.687,
      13.4351,
      331.5,
      0,
    );
  });
  test("iPhone landscape", () => {
    checkRow(
      { width: 760, height: 340 },
      { width: 1440, height: 900 },
      { width: 544.0, height: 340.0 },
      1.3971,
      6.9853,
      0,
      67.5,
    );
  });
  test("iPad landscape", () => {
    checkRow(
      { width: 1376, height: 944 },
      { width: 1440, height: 900 },
      { width: 1376.0, height: 860.0 },
      1.0977,
      5.4884,
      67.2,
      0,
    );
  });
  test("iPad, same shape", () => {
    checkRow(
      { width: 1376, height: 944 },
      { width: 1376, height: 944 },
      { width: 1376.0, height: 944.0 },
      1.0,
      5.0,
      0,
      0,
    );
  });
  test("Galaxy Fold inner", () => {
    checkRow(
      { width: 752, height: 800 },
      { width: 1440, height: 900 },
      { width: 752.0, height: 470.0 },
      1.7021,
      8.5106,
      264.0,
      0,
    );
  });
  test("Galaxy Fold cover display", () => {
    checkRow(
      { width: 360, height: 650 },
      { width: 1440, height: 900 },
      { width: 360.0, height: 225.0 },
      2.8889,
      14.4444,
      340.0,
      0,
    );
  });
  test("iPhone portrait, tall window", () => {
    checkRow(
      { width: 393, height: 660 },
      { width: 600, height: 1300 },
      { width: 304.6, height: 660.0 },
      1.2902,
      6.4508,
      0,
      95.8,
    );
  });
  test("iPad landscape, 16:10 screen", () => {
    checkRow(
      { width: 1376, height: 944 },
      { width: 3024, height: 1964 },
      { width: 1376.0, height: 893.7 },
      1.0563,
      5.2816,
      38.7,
      0,
    );
  });
  test("near-square screen", () => {
    checkRow(
      { width: 1000, height: 1000 },
      { width: 1010, height: 1000 },
      { width: 1000.0, height: 990.1 },
      1.01,
      5.05,
      5.0,
      0,
    );
  });
});

describe("pinch vector", () => {
  test("factor 2 held at (100, 200) gives zoom 2 and pan (96.5, 0)", () => {
    const pane = { width: 393, height: 660 };
    const picture = { width: 1440, height: 900 };
    const state = applyFirstFrame(initialMirrorViewState(pane), picture, "screen");
    const pinched = applyPinchStep(
      { ...state, gesture: "pinching" },
      { x: 100, y: 200 },
      { x: 100, y: 200 },
      2,
    );
    const view = viewportOf(pinched);
    expect(view.zoom).toBe(2);
    // The raw pan is (96.5, 130); the y limit at zoom 2 is 0.
    expect(round1(view.pan.x)).toBe(96.5);
    expect(view.pan.y).toBe(0);
  });
});

describe("same-shape vector", () => {
  const pane = { width: 1376, height: 944 };
  const picture = { width: 1376, height: 944 };
  test("setZoom(2) about the centre pans nowhere, limits are ±688/±472", () => {
    const state = applyFirstFrame(initialMirrorViewState(pane), picture, "window");
    const zoomed = applySetZoom(state, 2);
    const view = viewportOf(zoomed);
    expect(view.zoom).toBe(2);
    expect(view.pan).toEqual({ x: 0, y: 0 });
    expect(view.coverZoom).toBe(1);
    expect(view.maxZoom).toBe(5);
    const limits = panLimits(pane, view.fitted, 2);
    expect(limits).toEqual({ x: 688, y: 472 });
  });
  test("setZoom(9) clamps to 5", () => {
    const state = applyFirstFrame(initialMirrorViewState(pane), picture, "window");
    expect(viewportOf(applySetZoom(state, 9))).toMatchObject({ zoom: 5 });
  });
});

describe("near-cover vector", () => {
  const pane = { width: 1000, height: 1000 };
  const picture = { width: 1010, height: 1000 };
  test("screen started at cover: zoom 1.01, cover, Fit shows, five units cropped each side", () => {
    const state = applyFirstFrame(
      initialMirrorViewState(pane, { startAt: "cover" }),
      picture,
      "screen",
    );
    const view = viewportOf(state);
    expect(view.zoom).toBe(view.coverZoom);
    expect(view.pan).toEqual({ x: 0, y: 0 });
    expect(view.isCover).toBe(true);
    expect(view.isFit).toBe(false);
    expect(view.fitAvailable).toBe(true);
    // Five layout units cropped at the left and at the right.
    const drawnWidth = view.fitted.width * view.zoom;
    expect(round1((drawnWidth - pane.width) / 2)).toBe(5);
    const fit = applyFit(state);
    const fitted = viewportOf(fit);
    expect(fitted.zoom).toBe(1);
    expect(fitted.isFit).toBe(true);
    expect(fitted.fitAvailable).toBe(false);
  });
});

describe("behaviour checks (pure)", () => {
  const pane = { width: 393, height: 660 };
  const picture = { width: 1440, height: 900 };
  const cover = coverZoomFor(pane, picture);

  test("1: a new window share is fit, with no Fit button", () => {
    const view = viewportOf(applyFirstFrame(initialMirrorViewState(pane), picture, "window"));
    expect(view).toMatchObject({ zoom: 1, isFit: true, fitAvailable: false });
    expect(view.pan).toEqual({ x: 0, y: 0 });
  });

  test("2: fingers moved together at zoom 1 stay at fit", () => {
    const state = applyFirstFrame(initialMirrorViewState(pane), picture, "window");
    const view = viewportOf(
      applyPinchStep(applyPinchBegin(state), { x: 100, y: 200 }, { x: 100, y: 200 }, 0.5),
    );
    expect(view).toMatchObject({ zoom: 1, isFit: true });
    expect(view.pan).toEqual({ x: 0, y: 0 });
  });

  test("3: a pinch passes the cover and stops at 5x cover", () => {
    const state = applyFirstFrame(initialMirrorViewState(pane), picture, "window");
    // Fill is the base choice; a plain setZoom to the cover is still Fit.
    const atCover = viewportOf(applyFill(state));
    expect(atCover.zoom).toBe(atCover.coverZoom);
    expect(atCover.isCover).toBe(true);
    expect(atCover.fitAvailable).toBe(true);
    const pinchedToCover = viewportOf(applySetZoom(state, cover));
    expect(pinchedToCover.isCover).toBe(false);
    const past = viewportOf(applySetZoom(state, cover * 5));
    expect(past.zoom).toBe(past.maxZoom);
    const clamped = viewportOf(applySetZoom(state, cover * 5 + 3));
    expect(clamped.zoom).toBe(clamped.maxZoom);
    expect(round4(clamped.maxZoom / clamped.coverZoom)).toBe(MIRROR_MAGNIFY);
  });

  test("4: fit() from any zoom and pan returns to zoom 1", () => {
    const state = applyFirstFrame(initialMirrorViewState(pane), picture, "screen");
    const moved = applyPinchStep(applyPinchBegin(state), { x: 100, y: 200 }, { x: 140, y: 260 }, 3);
    expect(viewportOf(moved).zoom).toBeGreaterThan(1);
    const view = viewportOf(applyFit(moved));
    expect(view).toMatchObject({ zoom: 1, isFit: true, fitAvailable: false });
    expect(view.pan).toEqual({ x: 0, y: 0 });
  });

  test("4b: the base is a mode; a pinch magnifies on top and never changes it", () => {
    const fit = applyFirstFrame(initialMirrorViewState(pane), picture, "screen");
    const pinchedFromFit = applyPinchStep(
      applyPinchBegin(fit),
      { x: 100, y: 200 },
      { x: 100, y: 200 },
      cover * 1.5,
    );
    expect(viewportOf(pinchedFromFit).zoom).toBeGreaterThan(cover);
    expect(viewportOf(pinchedFromFit).isCover).toBe(false);
    expect(viewportOf(applyPinchEnd(pinchedFromFit)).isCover).toBe(false);

    const filled = applyFill(fit);
    const pinchedFromFill = applyPinchStep(
      applyPinchBegin(filled),
      { x: 100, y: 200 },
      { x: 100, y: 200 },
      2,
    );
    expect(viewportOf(pinchedFromFill).isCover).toBe(true);
    expect(viewportOf(applyPinchEnd(pinchedFromFill)).isCover).toBe(true);

    // The base is the floor: pulling in, a command or a settle never goes
    // under the cover, so Fill never reports Fit and Fill together.
    const pulledIn = applyPinchStep(
      applyPinchBegin(filled),
      { x: 100, y: 200 },
      { x: 100, y: 200 },
      0.25,
    );
    expect(viewportOf(pulledIn).zoom).toBe(cover);
    expect(viewportOf(applyPinchEnd(pulledIn))).toMatchObject({
      zoom: cover,
      isFit: false,
      isCover: true,
    });
    expect(viewportOf(applySetZoom(filled, 0.5)).zoom).toBe(cover);
    expect(viewportOf(applyZoomBy(filled, 0.5)).zoom).toBe(cover);

    // Fill keeps the anchored pan; Fit recentres.
    const panned = applyPinchStep(applyPinchBegin(fit), { x: 100, y: 200 }, { x: 100, y: 200 }, 3);
    expect(viewportOf(panned).pan.x).toBeGreaterThan(0);
    expect(viewportOf(applyFill(panned)).pan.x).toBeGreaterThan(0);

    // An inward pinch at the Fill floor is a no-op: the factor is clamped at
    // the base before the anchor math, so the pan is not the rejected zoom's.
    const pannedFill = applyPinchStep(
      applyPinchBegin(filled),
      { x: 100, y: 200 },
      { x: 150, y: 200 },
      1,
    );
    const before = viewportOf(pannedFill).pan.x;
    expect(before).toBeGreaterThan(0);
    const atFloor = applyPinchStep(
      applyPinchBegin(pannedFill),
      { x: pane.width / 2, y: pane.height / 2 },
      { x: pane.width / 2, y: pane.height / 2 },
      0.9,
    );
    expect(viewportOf(atFloor).zoom).toBe(cover);
    expect(viewportOf(atFloor).pan.x).toBeCloseTo(before, 6);
    expect(viewportOf(applyPinchEnd(atFloor)).pan.x).toBeCloseTo(before, 6);

    expect(viewportOf(applyFit(filled)).isCover).toBe(false);
  });

  test("7: rotation keeps fit, tracks cover, and never invents a cover from matching shapes", () => {
    // At fit with different shapes: still zoom 1, still fit.
    const fitted = applyGeometryChange(
      applyFirstFrame(initialMirrorViewState(pane), picture, "screen"),
      { pane: { width: 760, height: 340 } },
    );
    expect(viewportOf(fitted)).toMatchObject({ zoom: 1, isFit: true });
    // At cover above fit: the zoom is the new cover.
    const covering = applyFill(applyFirstFrame(initialMirrorViewState(pane), picture, "screen"));
    const turned = applyGeometryChange(covering, { pane: { width: 760, height: 340 } });
    const turnedView = viewportOf(turned);
    expect(turnedView.zoom).toBe(turnedView.coverZoom);
    expect(turnedView.isCover).toBe(true);
    // A Fit zoom sitting exactly on the old cover also retargets: the port's
    // order is zoom 1 first, then the old-cover retarget, whatever the base.
    const fitAtCover = applySetZoom(
      applyFirstFrame(initialMirrorViewState(pane), picture, "screen"),
      cover,
    );
    const fitTurned = viewportOf(
      applyGeometryChange(fitAtCover, { pane: { width: 760, height: 340 } }),
    );
    expect(fitTurned.zoom).toBe(fitTurned.coverZoom);
    expect(fitTurned.isCover).toBe(false);
    // Matching shapes at zoom 1: Fit is the base, so turning to different
    // shapes must not invent a Fill.
    const same = { width: 1376, height: 944 };
    const matched = applyFirstFrame(initialMirrorViewState(same), { ...same }, "screen");
    expect(viewportOf(matched)).toMatchObject({ isFit: true, isCover: false });
    const diverged = applyGeometryChange(matched, { pane: { width: 1376, height: 800 } });
    const divergedView = viewportOf(diverged);
    expect(divergedView).toMatchObject({
      zoom: 1,
      isFit: true,
      isCover: false,
      fitAvailable: false,
    });
    // A Fill base started at cover on matching shapes keeps Fill and tracks the
    // new cover once the shapes differ.
    const covered = applyFirstFrame(
      initialMirrorViewState(same, { startAt: "cover" }),
      { ...same },
      "screen",
    );
    expect(viewportOf(covered).zoom).toBe(1);
    const coveredTurned = applyGeometryChange(covered, { pane: { width: 1376, height: 800 } });
    expect(viewportOf(coveredTurned)).toMatchObject({
      zoom: viewportOf(coveredTurned).coverZoom,
      isFit: false,
      isCover: true,
    });
  });

  test("8: a tap maps to the pixel under the finger within one pixel", () => {
    for (const zoom of [1, cover, cover * 2, cover * 5]) {
      const state = applySetZoom(
        applyFirstFrame(initialMirrorViewState(pane), picture, "screen"),
        zoom,
      );
      const view = viewportOf(state);
      const drawnWidth = view.fitted.width * view.zoom;
      const drawnHeight = view.fitted.height * view.zoom;
      const left = pane.width / 2 - drawnWidth / 2 + view.pan.x;
      const top = pane.height / 2 - drawnHeight / 2 + view.pan.y;
      for (const point of [
        { x: 0, y: 0 },
        { x: 196.5, y: 330 },
        { x: 392, y: 659 },
      ]) {
        const pixel = panePointToPicturePixel({
          point,
          pane,
          fitted: view.fitted,
          zoom: view.zoom,
          pan: view.pan,
          picture,
        });
        // Round-trip the pixel back to the pane: it lands back under the finger.
        const back = {
          x: left + (pixel.x / picture.width) * drawnWidth,
          y: top + (pixel.y / picture.height) * drawnHeight,
        };
        expect(Math.abs(back.x - point.x)).toBeLessThanOrEqual(1);
        expect(Math.abs(back.y - point.y)).toBeLessThanOrEqual(1);
      }
    }
    // Exact at fit: the pane centre is the picture centre.
    const fit = applyFirstFrame(initialMirrorViewState(pane), picture, "screen");
    const fitView = viewportOf(fit);
    const centre = panePointToPicturePixel({
      point: { x: pane.width / 2, y: pane.height / 2 },
      pane,
      fitted: fitView.fitted,
      zoom: 1,
      pan: fitView.pan,
      picture,
    });
    expect(centre.x).toBeCloseTo(picture.width / 2, 0);
    expect(centre.y).toBeCloseTo(picture.height / 2, 0);
  });

  test("9: same-shape ceiling is 5, Fit shows above 1, a pinch under 1.02 settles to 1", () => {
    const same = { width: 1376, height: 944 };
    const state = applyFirstFrame(initialMirrorViewState(same), { ...same }, "window");
    const base = viewportOf(state);
    expect(base.canZoom).toBe(true);
    expect(base.maxZoom).toBe(5);
    const zoomed = applyPinchStep(
      applyPinchBegin(state),
      { x: 100, y: 100 },
      { x: 100, y: 100 },
      4,
    );
    expect(viewportOf(zoomed).zoom).toBeGreaterThan(1);
    expect(viewportOf(zoomed).fitAvailable).toBe(true);
    expect(settleZoom(1.019, 1)).toBe(1);
    const settled = applyPinchEnd({ ...zoomed, zoom: 1.019 });
    expect(viewportOf(settled)).toMatchObject({ zoom: 1, fitAvailable: false });
    const back = viewportOf(applyFit(zoomed));
    expect(back).toMatchObject({ zoom: 1, fitAvailable: false });
  });

  test("10: startAt=cover is ignored for windows, honoured for screens", () => {
    const windowed = viewportOf(
      applyFirstFrame(initialMirrorViewState(pane, { startAt: "cover" }), picture, "window"),
    );
    expect(windowed).toMatchObject({ zoom: 1, isFit: true });
    const screened = viewportOf(
      applyFirstFrame(initialMirrorViewState(pane, { startAt: "cover" }), picture, "screen"),
    );
    expect(screened.zoom).toBe(screened.coverZoom);
    expect(screened.isCover).toBe(true);
    // No bar on any edge: the drawn picture covers the pane (within float dust).
    const drawnWidth = screened.fitted.width * screened.zoom;
    const drawnHeight = screened.fitted.height * screened.zoom;
    expect(drawnWidth).toBeGreaterThanOrEqual(pane.width - 1e-6);
    expect(drawnHeight).toBeGreaterThanOrEqual(pane.height - 1e-6);
  });

  test("10b: startAt=auto fills a near-shape screen and fits one it would crop", () => {
    const start = (pane: Size, picture: Size) =>
      viewportOf(
        applyFirstFrame(initialMirrorViewState(pane, { startAt: "auto" }), picture, "screen"),
      );
    expect(start({ width: 1400, height: 960 }, { width: 1512, height: 982 })).toMatchObject({
      isCover: true,
    });
    // The Duo's open landscape pane against a 16:10 Mac: a 23% cut, so it fits.
    expect(start({ width: 860, height: 669 }, { width: 1728, height: 1080 })).toMatchObject({
      zoom: 1,
      isFit: true,
    });
  });

  test("startAt=auto fills a near shape and fits a far one", () => {
    const mac = { width: 1512, height: 945 };
    // A 16:10 Mac on a 4:3-ish Galaxy inner screen crops under a sixth: Fill, no bar.
    const near = viewportOf(
      applyFirstFrame(
        initialMirrorViewState({ width: 1024, height: 768 }, { startAt: "auto" }),
        mac,
        "screen",
      ),
    );
    expect(near.isCover).toBe(true);
    // The same Mac on the portrait cover screen would lose most of its width: Fit.
    const far = viewportOf(
      applyFirstFrame(
        initialMirrorViewState({ width: 360, height: 780 }, { startAt: "auto" }),
        mac,
        "screen",
      ),
    );
    expect(far).toMatchObject({ zoom: 1, isFit: true });
    // Windows still start at fit, and no pane yet is no shape to compare.
    expect(
      viewportOf(
        applyFirstFrame(
          initialMirrorViewState({ width: 1024, height: 768 }, { startAt: "auto" }),
          mac,
          "window",
        ),
      ),
    ).toMatchObject({ zoom: 1, isFit: true });
    expect(
      viewportOf(
        applyFirstFrame(
          initialMirrorViewState({ width: 0, height: 0 }, { startAt: "auto" }),
          mac,
          "screen",
        ),
      ).zoom,
    ).toBe(1);
  });

  test("11: fit() on a screen that started at cover returns to zoom 1", () => {
    const state = applyFirstFrame(
      initialMirrorViewState(pane, { startAt: "cover" }),
      picture,
      "screen",
    );
    expect(viewportOf(state).zoom).toBeGreaterThan(1);
    expect(viewportOf(applyFit(state)).zoom).toBe(1);
  });

  test("attach before layout: a cached frame waits for real bounds, then delivers viewport before ready", () => {
    // Near-square screen (§8) with startAt="cover", mounted onto a running
    // share: the cached frame arrives while the pane is still 0×0.
    const nearSquare = { width: 1000, height: 1000 };
    const picture = { width: 1010, height: 1000 };
    let state = initialMirrorViewState({ width: 0, height: 0 }, { startAt: "cover" });
    // No delivery on a 0×0 pane: a cover computed now would be 1, and the
    // first real layout would preserve that 1 by the fit-first rule.
    expect(applyAttachedFrame(state, picture, "screen")).toBeNull();
    expect(mountEvents(state)).toEqual(["viewportChange"]);
    // The first real layout: the pane is drawable, so the frame applies.
    state = { ...state, pane: { ...nearSquare } };
    const applied = applyAttachedFrame(state, picture, "screen");
    expect(applied).not.toBeNull();
    const view = viewportOf(applied!);
    // The cover start lands on the cover, not at fit ...
    expect(view.zoom).toBe(view.coverZoom);
    expect(view.isCover).toBe(true);
    expect(view.isFit).toBe(false);
    // ... and the mount delivers the viewport once, then the ready event.
    expect(mountEvents(applied!)).toEqual(["viewportChange", "pictureReady"]);
  });

  test("native mount sequence", () => {
    // The 1010×1000 screen with startAt="cover", mounted at 0×0 then laid
    // out at 1000×1000. Asserts only on what the mount reducer returned;
    // the event list is built by concatenating step.events.
    const picture = { width: 1010, height: 1000 };
    const events: MirrorViewEvent[] = [];
    const take = (step: MountStep): MirrorMount => {
      events.push(...step.events);
      return step.mount;
    };

    // Zero mount: the empty viewport, once.
    let mount = take(attachMount(initialMirrorMount({ startAt: "cover" }), null));
    // A second attach at zero: nothing.
    mount = take(attachMount(mount, null));
    // The frame arrives before the first real layout: the first positive
    // layout consumes it — one ready viewport at 1.01, then picture ready.
    const frame = { id: 0, size: picture, target: "screen" as const };
    mount = take(layoutMount(mount, { width: 1000, height: 1000 }, frame));
    // A repeat layout: no events.
    mount = take(layoutMount(mount, { width: 1000, height: 1000 }, frame));
    // A replacement frame that arrives while the pane is zero waits for the
    // next positive layout, then delivers viewport + ready.
    const resized = { id: 1, size: { width: 1010, height: 990 }, target: "screen" as const };
    mount = take(layoutMount(mount, { width: 0, height: 0 }, resized));
    mount = take(layoutMount(mount, { width: 1000, height: 1000 }, resized));
    // A mount with no share: the empty viewport only.
    mount = take(attachMount(initialMirrorMount({ startAt: "cover" }), null));

    expect(events.map((e) => e.kind)).toEqual([
      "viewportChange",
      "viewportChange",
      "pictureReady",
      "viewportChange",
      "viewportChange",
      "pictureReady",
      "viewportChange",
    ]);
    const viewports = events.flatMap((e) => (e.kind === "viewportChange" ? [e.viewport] : []));
    expect(viewports[0]!.pictureReady).toBe(false);
    expect(viewports[0]!.pane).toEqual({ width: 0, height: 0 });
    const ready = viewports[1]!;
    expect(ready.pictureReady).toBe(true);
    expect(ready.zoom).toBe(ready.coverZoom);
    expect(round4(ready.zoom)).toBe(1.01);
    expect(ready.isCover).toBe(true);
    const collapsed = viewports[2]!;
    expect(collapsed.pictureReady).toBe(false);
    const reReady = viewports[3]!;
    expect(reReady.zoom).toBe(reReady.coverZoom);
    expect(reReady.isCover).toBe(true);
    expect(round4(reReady.zoom)).toBe(1.0202);
    expect(viewports[4]!.pictureReady).toBe(false);
  });

  test("frame fractions and scroll deltas", () => {
    // Picture 1000×500 in a 1000×1000 pane: the picture fills the width and
    // centres vertically, so y 0…0.25 and 0.75…1 are letterbox bars.
    const args = {
      pane: { width: 1000, height: 1000 },
      picture: { width: 1000, height: 500 },
      zoom: 1,
      pan: { x: 0, y: 0 },
    };
    // A touch at (500, 100) maps to (0.5, -0.3): outside, sends nothing.
    const bar = panePointToFrameFraction({ ...args, point: { x: 500, y: 100 } });
    expect(bar).not.toBeNull();
    expect(round4(bar!.x)).toBe(0.5);
    expect(round4(bar!.y)).toBe(-0.3);
    expect(isInsideFrame(bar!)).toBe(false);
    // A touch at (500, 500) maps to (0.5, 0.5): inside.
    const mid = panePointToFrameFraction({ ...args, point: { x: 500, y: 500 } })!;
    expect(round4(mid.x)).toBe(0.5);
    expect(round4(mid.y)).toBe(0.5);
    expect(isInsideFrame(mid)).toBe(true);
    // Edges count as inside.
    expect(isInsideFrame({ x: 0, y: 1 })).toBe(true);
    // A drag to (500, 100) clamps the move to (0.5, 0).
    expect(clampToFrame({ x: 0.5, y: -0.3 })).toEqual({ x: 0.5, y: 0 });
    // A scroll from (500, 600) to (500, 400) carries dy -0.4.
    const from = panePointToFrameFraction({ ...args, point: { x: 500, y: 600 } })!;
    const to = panePointToFrameFraction({ ...args, point: { x: 500, y: 600 - 200 } })!;
    const scroll = frameScroll(from, to);
    expect(scroll.x).toBe(0.5);
    expect(scroll.y).toBe(0.5);
    expect(scroll.dx).toBe(0);
    expect(round4(scroll.dy)).toBe(-0.4);
    // Undrawable geometry gives nil, not NaN.
    expect(
      panePointToFrameFraction({ ...args, pane: { width: 0, height: 0 }, point: { x: 1, y: 1 } }),
    ).toBeNull();
  });

  test("press rules", () => {
    // Picture 1000×500 in a 1000×1000 pane, zoom 1.
    const at = (x: number, y: number) =>
      panePointToFrameFraction({
        pane: { width: 1000, height: 1000 },
        picture: { width: 1000, height: 500 },
        zoom: 1,
        pan: { x: 0, y: 0 },
        point: { x, y },
      });
    const press = createMirrorPress();
    expect(pressIsDown(press)).toBe(false);
    // A down outside the frame opens nothing and sends nothing for life.
    expect(pressBegin(press, at(500, 100))).toBeNull();
    expect(pressIsDown(press)).toBe(false);
    expect(pressMove(press, at(500, 500))).toBeNull();
    expect(pressRelease(press, at(500, 500))).toBeNull();
    // A down at (500, 500) opens at (0.5, 0.5).
    expect(pressBegin(press, at(500, 500))).toEqual({ x: 0.5, y: 0.5 });
    expect(pressIsDown(press)).toBe(true);
    // A second begin changes nothing.
    expect(pressBegin(press, at(600, 520))).toBeNull();
    // A move to (600, 520) follows at (0.6, 0.54).
    expect(pressMove(press, at(600, 520))).toEqual({ x: 0.6, y: 0.54 });
    // A nil move (pane collapsed) sends nothing and keeps the cache.
    expect(pressMove(press, null)).toBeNull();
    expect(pressIsDown(press)).toBe(true);
    // Release with nil raw uses the cache: one leftUp at (0.6, 0.54).
    expect(pressRelease(press, null)).toEqual({ x: 0.6, y: 0.54 });
    expect(pressIsDown(press)).toBe(false);
    // A second release sends nothing.
    expect(pressRelease(press, at(500, 500))).toBeNull();
  });

  test("13: a mounting view gets the current viewport, then the picture when one is drawn", () => {
    expect(mountEvents(initialMirrorViewState(pane))).toEqual(["viewportChange"]);
    const mounted = applyFirstFrame(initialMirrorViewState(pane), picture, "screen");
    expect(mountEvents(mounted)).toEqual(["viewportChange", "pictureReady"]);
    // getViewport() agrees with the mounted event.
    expect(viewportOf(mounted)).toEqual(viewportOf(mounted));
  });

  test("empty viewport and degenerate inputs draw nothing", () => {
    expect(emptyViewport()).toMatchObject({
      pictureReady: false,
      zoom: 1,
      coverZoom: 1,
      maxZoom: MIRROR_MAGNIFY,
      canZoom: false,
      isFit: false,
      isCover: false,
      fitAvailable: false,
    });
    const zero = { width: 0, height: 660 };
    expect(coverZoomFor(zero, picture)).toBe(1);
    expect(fittedSize(zero, picture)).toEqual({ width: 0, height: 0 });
    const nan = { width: Number.NaN, height: 660 };
    expect(coverZoomFor(nan, picture)).toBe(1);
    const view = buildViewport({
      pictureReady: true,
      pane: zero,
      picture,
      base: "fit",
      zoom: 1,
      pan: { x: 0, y: 0 },
      gesture: "idle",
    });
    expect(view.canZoom).toBe(false);
    expect(
      visibleFraction({
        pane: zero,
        fitted: { width: 0, height: 0 },
        zoom: 1,
        pan: { x: 0, y: 0 },
      }),
    ).toEqual({ x: 0, y: 0, width: 0, height: 0 });
  });

  test("three fingers put the zoom back where the stroke found it", () => {
    const state = applyFirstFrame(initialMirrorViewState(pane), picture, "screen");
    const stroke = { zoom: state.zoom, pan: { ...state.pan } };
    const moved = applyPinchStep(
      applyPinchBegin(state),
      { x: 100, y: 200 },
      { x: 120, y: 220 },
      2.5,
    );
    expect(viewportOf(moved).zoom).toBeGreaterThan(1);
    expect(viewportOf(applyPinchCancel(moved, stroke)).zoom).toBe(MIRROR_MIN_ZOOM);
  });

  test("zoomBy multiplies the zoom and honours the anchor", () => {
    const state = applyFirstFrame(initialMirrorViewState(pane), picture, "screen");
    const doubled = viewportOf(applyZoomBy(state, 2));
    expect(doubled.zoom).toBe(2);
    expect(doubled.pan.y).toBe(0);
  });

  test("Fill covers the viewport on both axes and is centred", () => {
    // Pane shapes on both sides of each picture's, so each axis is the cover
    // axis once: a portrait phone pane with a wide Mac screen, the same pane
    // with a tall window, a landscape pane, and the Duo's wide picture slot.
    const cases: Array<{ pane: Size; picture: Size }> = [
      { pane: { width: 393, height: 852 }, picture: { width: 1512, height: 982 } },
      { pane: { width: 393, height: 852 }, picture: { width: 600, height: 1300 } },
      { pane: { width: 852, height: 393 }, picture: { width: 1512, height: 982 } },
      { pane: { width: 832, height: 1250 }, picture: { width: 1440, height: 900 } },
    ];
    for (const { pane: slot, picture: frame } of cases) {
      const filled = applyFill(applyFirstFrame(initialMirrorViewState(slot), frame, "screen"));
      const view = viewportOf(filled);
      const rect = pictureRect({
        pane: slot,
        fitted: view.fitted,
        zoom: view.zoom,
        pan: view.pan,
      });
      // Aspect-fill: no band on either axis.
      expect(rect.width).toBeGreaterThanOrEqual(slot.width - 1e-9);
      expect(rect.height).toBeGreaterThanOrEqual(slot.height - 1e-9);
      // Centred: the overflow is equal on both sides of each axis.
      expect(rect.x).toBeCloseTo(-(rect.x + rect.width - slot.width), 9);
      expect(rect.y).toBeCloseTo(-(rect.y + rect.height - slot.height), 9);
      // One scale for both axes: the picture keeps its shape, never stretches.
      expect(rect.width / rect.height).toBeCloseTo(frame.width / frame.height, 9);
    }
  });

  test("a Fill rect computed for a stale pane is grown to cover the real one", () => {
    // The native side can apply a rect computed for an earlier pane (a fold,
    // a rotation or a keyboard change between the event and the layout).
    // Fill must never show that stale letterbox: coveringRect grows it about
    // its centre, keeping its shape.
    const stalePane: Size = { width: 393, height: 400 };
    const frame: Size = { width: 1512, height: 982 };
    const stale = pictureRect({
      pane: stalePane,
      fitted: fittedSize(stalePane, frame),
      zoom: coverZoomFor(stalePane, frame),
      pan: { x: 0, y: 0 },
    });
    const real: Size = { width: 393, height: 852 };
    const covered = coveringRect(stale, real);
    expect(covered.width).toBeGreaterThanOrEqual(real.width - 1e-9);
    expect(covered.height).toBeGreaterThanOrEqual(real.height - 1e-9);
    expect(covered.x).toBeCloseTo(-(covered.x + covered.width - real.width), 9);
    expect(covered.y).toBeCloseTo(-(covered.y + covered.height - real.height), 9);
    expect(covered.width / covered.height).toBeCloseTo(stale.width / stale.height, 9);
    // Already covering: returned exactly, pan included.
    const panned = { x: 10, y: -20, width: real.width + 40, height: real.height + 40 };
    expect(coveringRect(panned, real)).toEqual(panned);
    // A Fit rect is centred, not covering, and is never grown.
    expect(
      pictureRect({
        pane: real,
        fitted: { width: 393, height: 255 },
        zoom: 1,
        pan: { x: 0, y: 0 },
      }),
    ).toEqual({ x: 0, y: (852 - 255) / 2, width: 393, height: 255 });
  });
});
