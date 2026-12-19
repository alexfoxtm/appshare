/**
 * The shared Duo rail resolution: one right band, targets on its axis, the
 * system capsule cleared by its own reported limits, and no tap ever placed
 * inside an active exclusion or a partial viewport.
 */

import { expect, test } from "vite-plus/test";

import {
  duoRailColumn,
  duoRailLanePadding,
  duoRailPanelStyle,
  resolveDuoRail,
  resolveDuoRailForOwner,
  type DuoRailInput,
} from "./duoRail";

const SAVED = {
  width: 951,
  height: 669,
  safeArea: { top: 0, right: 84, bottom: 34, left: 0 },
  rightBarInsets: { top: 60, right: 0, bottom: 0, left: 0 },
  reservedRegions: [],
} as const;

type ResolveOverrides = Omit<Partial<DuoRailInput>, "metrics"> & {
  metrics?: Partial<DuoRailInput["metrics"]>;
};

function resolve(overrides: ResolveOverrides) {
  const { metrics, ...rest } = overrides;
  return resolveDuoRail({
    metrics: { ...SAVED, ...metrics },
    targetSize: 44,
    footerSize: 44,
    ...rest,
  });
}

test("one right band: R = max(56, safe right), targets on its axis, capsule cleared exactly", () => {
  const layout = resolve({});
  // 951 - max(56, 84) = 867; the band midpoint stays 951 - 42 = 909, but the
  // pictured capsule's optical center is 951 - 48 = 903.
  expect(layout.panel).toEqual({ x: 867, y: 0, width: 84, height: 669 });
  expect(layout.width).toBe(84);
  expect(layout.axisX).toBe(909);
  expect(layout.centerX).toBe(903);
  expect(layout.contentRight).toBe(867);
  expect(layout.contentReservation).toBe(84);
  // 44 pt target centered on 903; the first hit frame starts on the tallest
  // observed capsule: 214 pt painted plus 8 pt, rounded to the 4 pt grid.
  expect(layout.first).toEqual({ x: 881, y: 226, width: 44, height: 44 });
  expect(layout.first.y - 2).toBe(224);
  expect(layout.viewport).toEqual({ x: 867, y: 224, width: 84, height: 411 });
  // Pinned footer ends on the safe floor (669 - 34 = 635).
  expect(layout.footer).toEqual({ x: 881, y: 589, width: 44, height: 44 });
  expect(layout.footer!.y + 44 + 2).toBe(635);
  expect(layout.fallback).toBe(false);
  // The same edges at 3x: boundary 2601 px, control center 2709 px, first hit 672 px.
  expect([layout.panel.x * 3, layout.centerX * 3, layout.viewport.y * 3]).toEqual([
    2601, 2709, 672,
  ]);

  // Terminal's 48 pt target keeps the same axis.
  const terminal = resolve({ targetSize: 48 });
  expect(terminal.first).toEqual({ x: 879, y: 226, width: 48, height: 48 });

  // The capsule floor is independent of the safe top and never added to it.
  expect(resolve({ metrics: { safeArea: { ...SAVED.safeArea, top: 100 } } }).first.y - 2).toBe(224);
  expect(
    resolve({ metrics: { rightBarInsets: { top: 120, right: 0, bottom: 0, left: 0 } } }).first.y -
      2,
  ).toBe(120);
  // A reported Live Activity capsule wins over the estimate, never adds to it.
  expect(
    resolve({ metrics: { rightBarInsets: { top: 214, right: 0, bottom: 0, left: 0 } } }).first.y -
      2,
  ).toBe(214);
  // A complete frame wins over the estimate, never adds to it.
  expect(
    resolve({
      metrics: {
        reservedRegions: [{ kind: "occlusion", x: 867, y: 0, width: 84, height: 214 }],
      },
    }).first.y - 2,
  ).toBe(214);
  // A top obstruction inside the capsule never lowers the floor: max, not sum.
  expect(
    resolve({
      metrics: {
        reservedRegions: [{ kind: "occlusion", x: 867, y: 0, width: 84, height: 80 }],
      },
    }).first.y - 2,
  ).toBe(224);

  // Saved simulator, 673 x 841, right 47 with a confirmed free lane: 56 wide.
  const narrow = resolve({
    metrics: {
      width: 673,
      height: 841,
      safeArea: { top: 0, right: 47, bottom: 34, left: 0 },
      rightBarInsets: { top: 0, right: 0, bottom: 0, left: 0 },
    },
  });
  expect(narrow.panel).toEqual({ x: 617, y: 0, width: 56, height: 841 });
  expect(narrow.axisX).toBe(645);
  // The optical center is the photographed inner display's, not a global
  // W - 48 rule: this owner keeps its band midpoint.
  expect(narrow.centerX).toBe(645);

  // No right inset: the design column, flush.
  const plain = resolve({
    metrics: { safeArea: { top: 0, right: 0, bottom: 34, left: 0 }, rightBarInsets: undefined },
  });
  expect(plain.panel).toEqual({ x: 895, y: 0, width: 56, height: 669 });

  // Safe top, keyboard and stale off-owner frames move the viewport, never the panel.
  const varied = [
    resolve({ metrics: { safeArea: { ...SAVED.safeArea, top: 40 } } }),
    resolve({ keyboardTop: 600 }),
    resolve({
      metrics: { reservedRegions: [{ kind: "occlusion", x: 951, y: 0, width: 84, height: 669 }] },
    }),
  ];
  for (const variedLayout of varied) expect(variedLayout.panel).toEqual(layout.panel);
  expect(resolve({ keyboardTop: 600 }).footer!.y + 44 + 2).toBeLessThanOrEqual(600);
  expect(varied[2]!.fallback).toBe(false);

  // The native bar's right edge bounds the WHOLE hit target: 951 - 84 = 867.
  // The band cannot host a legal target, so one 56 pt panel sits against it.
  const barRight = resolve({
    metrics: { rightBarInsets: { top: 60, right: 84, bottom: 0, left: 0 } },
  });
  // The controls sit against the bar's limit, but the panel paints on to the
  // owner's right edge: no strip of content between it and the hardware.
  expect(barRight.panel).toEqual({ x: 811, y: 0, width: 140, height: 669 });
  expect(barRight.panel.x + barRight.panel.width).toBe(951);
  expect(barRight.axisX).toBe(839);
  expect(barRight.contentReservation).toBe(140);
  expect(barRight.first).toEqual({ x: 817, y: 62, width: 44, height: 44 });
  expect(barRight.footer).toEqual({ x: 817, y: 589, width: 44, height: 44 });
  for (const target of [barRight.first, barRight.footer!]) {
    expect(target.x + target.width + 2).toBeLessThanOrEqual(867);
  }
  expect(barRight.fallback).toBe(true);

  // A smaller limit keeps the flush band and only moves the target inside it.
  const clamped = resolve({
    metrics: { rightBarInsets: { top: 60, right: 20, bottom: 0, left: 0 } },
  });
  expect(clamped.panel).toEqual(layout.panel);
  expect(clamped.axisX).toBe(909);
  // 903 already fits the bar's right edge at 931, so no further clamp.
  expect(clamped.centerX).toBe(903);
  expect(clamped.first.x).toBe(881);
  expect(clamped.first.x + 44 + 2).toBe(927);
  expect(clamped.footer!.x).toBe(881);
  // Small enough and the target stays exactly on the optical center.
  expect(
    resolve({ metrics: { rightBarInsets: { top: 60, right: 4, bottom: 0, left: 0 } } }).first.x,
  ).toBe(881);

  // The clamped target, not the band's axis, is the geometry: with the bar's
  // right edge at 951 - 36 = 915 the target centers on 891 (hit 867...915).
  // Centering it on the 903 optical center would end its hit frame at 927, 12 pt over.
  const clamped36 = resolve({
    metrics: { rightBarInsets: { top: 60, right: 36, bottom: 0, left: 0 } },
  });
  expect(clamped36.panel).toEqual(layout.panel);
  expect(clamped36.axisX).toBe(909);
  expect(clamped36.centerX).toBe(891);
  expect(clamped36.first.x).toBe(869);
  expect(clamped36.first.x + 44 + 2).toBe(915);
  expect(clamped36.footer!.x).toBe(869);

  // At 38 pt the button itself would overlap the panel border by 1 pt.
  const tight = resolve({
    metrics: { rightBarInsets: { ...SAVED.rightBarInsets, right: 38 } },
  });
  expect(tight.fallback).toBe(true);
  expect(tight.first.x).toBeGreaterThanOrEqual(tight.panel.x + 1);
  expect(tight.first.x + tight.first.width + 2).toBeLessThanOrEqual(951 - 38);

  // A 1 pt sliver is not a viewport: the panel relocates instead of clipping.
  const sliver = resolve({
    metrics: {
      reservedRegions: [{ kind: "occlusion", x: 867, y: 60, width: 84, height: 574 }],
    },
  });
  expect(sliver.fallback).toBe(true);
  expect(sliver.panel.x).toBeLessThan(867);
  expect(sliver.first.height).toBe(44);
  expect(sliver.first.y + 44 + 2).toBeLessThanOrEqual(669 - 34);
  expect(sliver.footer!.y + 44 + 2).toBeLessThanOrEqual(669 - 34);

  // A division below the keyboard does not consume the free interval above it.
  const divided = resolve({
    keyboardTop: 320,
    metrics: {
      reservedRegions: [{ kind: "division", x: 0, y: 330, width: 951, height: 10 }],
    },
  });
  expect(divided.viewport).toEqual({ x: 867, y: 224, width: 84, height: 96 });
  expect(divided.first).toEqual(layout.first);
  expect(divided.footerInScroll).toBe(true);

  // The capsule floor stops at the band. A short viewport can still fit a
  // complete toolbar beside it, above the keyboard.
  const ime = resolve({
    keyboardTop: 230,
    metrics: {
      reservedRegions: [{ kind: "occlusion", x: 867, y: 60, width: 84, height: 175 }],
    },
  });
  expect(ime.contentReservation).toBe(140);
  expect(ime.panel.x).toBe(811);
  expect(ime.first).toEqual({ x: 817, y: 62, width: 44, height: 44 });
  expect(ime.footer).toEqual({ x: 817, y: 184, width: 44, height: 44 });
  // Without the keyboard the same obstruction still leaves the band usable.
  expect(
    resolve({
      metrics: {
        reservedRegions: [{ kind: "occlusion", x: 867, y: 60, width: 84, height: 175 }],
      },
    }).contentReservation,
  ).toBe(84);
});

test("a full-height exclusion never leaves a tap inside the band", () => {
  const layout = resolve({
    metrics: {
      reservedRegions: [{ kind: "occlusion", x: 867, y: 0, width: 84, height: 669 }],
    },
  });
  expect(layout.fallback).toBe(true);
  // An occlusion never keeps the panel off the hardware edge: it reaches 951.
  expect(layout.panel.x + layout.panel.width).toBe(951);
  expect(layout.contentReservation).toBe(140);
  for (const target of [layout.first, layout.footer!]) {
    expect(target.x + target.width + 2).toBeLessThanOrEqual(867);
    expect(target.y + target.height + 2).toBeLessThanOrEqual(669 - 34);
  }

  // A wider exclusion pushes the panel farther left instead of stopping early.
  const wide = resolve({
    metrics: {
      reservedRegions: [{ kind: "occlusion", x: 800, y: 0, width: 151, height: 669 }],
    },
  });
  expect(wide.fallback).toBe(true);
  expect(wide.panel).toEqual({ x: 744, y: 0, width: 207, height: 669 });
  expect(wide.contentReservation).toBe(207);
  expect(wide.first.x).toBe(750);
  expect(wide.footer!.x).toBe(750);
  for (const target of [wide.first, wide.footer!]) {
    expect(target.x + target.width + 2).toBeLessThanOrEqual(800);
    expect(target.y + target.height + 2).toBeLessThanOrEqual(669 - 34);
  }

  // With nowhere left, no control is drawn at all rather than a clipped one.
  const none = resolve({
    metrics: {
      reservedRegions: [{ kind: "occlusion", x: 0, y: 0, width: 951, height: 669 }],
    },
  });
  expect(none.fallback).toBe(true);
  expect(none.first.height).toBe(0);
  expect(none.footer).toBeNull();
  expect(none.footerInScroll).toBe(true);
});

test("a fallback never selects the band it could not confirm", () => {
  // 979 - 84 = 895: the band the resolver was not able to place a target in.
  const unconfirmed = resolve({
    metrics: {
      width: 979,
      safeArea: { ...SAVED.safeArea, right: 84 },
      rightBarInsets: { top: 60, right: 0, bottom: 0, left: 0 },
    },
    keyboardTop: 40,
  });
  expect(unconfirmed.fallback).toBe(true);
  expect(unconfirmed.panel).toEqual({ x: 923, y: 0, width: 56, height: 669 });
  expect(unconfirmed.panel.x).not.toBe(895);
  expect(unconfirmed.panel.width).not.toBe(84);
  expect(unconfirmed.first.height).toBe(0);
  expect(unconfirmed.footer).toBeNull();
  expect(unconfirmed.footerInScroll).toBe(true);

  // Without native bar geometry the usable edge is the band's own left edge.
  const kept = resolve({
    metrics: {
      width: 979,
      safeArea: { ...SAVED.safeArea, right: 84 },
      rightBarInsets: undefined,
      reservedRegions: [{ kind: "occlusion", x: 0, y: 0, width: 979, height: 669 }],
    },
  });
  expect(kept.fallback).toBe(true);
  expect(kept.panel).toEqual({ x: 839, y: 0, width: 140, height: 669 });
});

test("an unconfirmed band keeps one flush surface and clears the photographed capsule", () => {
  // Saved Duo geometry (951 x 669, right 84) with no native bar report and no
  // localized occlusion. The system band is the rail: one surface, one
  // reservation, and the capsule reserved from the photograph on top.
  const pending = resolve({
    metrics: { rightBarInsets: undefined, reservedRegions: [] },
  });
  // 951 - 84 = 867 is both the panel's left edge and the content's.
  expect(pending.panel).toEqual({ x: 867, y: 0, width: 84, height: 669 });
  expect(pending.contentReservation).toBe(84);
  expect(pending.fallback).toBe(false);
  expect(pending.first).toEqual({ x: 881, y: 226, width: 44, height: 44 });
  expect(pending.footer).toEqual({ x: 881, y: 589, width: 44, height: 44 });

  // A synthetic clear bar is not evidence that the capsule is gone: a reported
  // top of 0, like the photographed 60, stays under the floor.
  const clear = resolve({
    metrics: { rightBarInsets: { top: 0, right: 0, bottom: 0, left: 0 } },
  });
  expect(clear.panel).toEqual(pending.panel);
  expect(clear.first).toEqual(pending.first);

  // With the native bar confirming the band free, the flush band is kept.
  const confirmed = resolve({});
  expect(confirmed.panel).toEqual({ x: 867, y: 0, width: 84, height: 669 });
  expect(confirmed.fallback).toBe(false);

  // Without a right status band the safe top is the only reserve: at 673 wide
  // with right 47 the design column still ends at the owner's edge.
  const narrow = resolve({
    metrics: {
      width: 673,
      height: 841,
      safeArea: { top: 0, right: 47, bottom: 34, left: 0 },
      rightBarInsets: undefined,
    },
  });
  expect(narrow.panel).toEqual({ x: 617, y: 0, width: 56, height: 841 });
  expect(narrow.contentReservation).toBe(56);
  expect(narrow.first.y - 2).toBe(0);
});

test("one owner resolution: the owner's bounds and safe area, the observer's limits", () => {
  const owner = { width: 951, height: 669 };
  const insets = { top: 0, right: 84, bottom: 34, left: 0 };
  const metrics = {
    rightBarInsets: { top: 60, right: 36, bottom: 0, left: 0 },
    reservedRegions: [{ kind: "occlusion" as const, x: 867, y: 0, width: 84, height: 214 }],
  };
  const layout = resolveDuoRailForOwner({
    metrics,
    insets,
    owner,
    targetSize: 44,
    footerSize: 44,
  });
  // The owner's bounds and safe area, not the observer's: exactly the shared call.
  expect(layout).toEqual(
    resolveDuoRail({
      metrics: { ...metrics, ...owner, safeArea: insets },
      targetSize: 44,
      footerSize: 44,
    }),
  );
  expect(layout.panel).toEqual({ x: 867, y: 0, width: 84, height: 669 });
  expect(layout.contentReservation).toBe(951 - layout.panel.x);
  // The native bar limit clamps the lane, and a complete occlusion frame wins
  // over the capsule estimate; neither moves the panel off the owner's edge.
  expect(layout.centerX).toBe(891);
  expect(layout.first.y - 2).toBe(214);
  // No report yet keeps the same owner band and reservation.
  const pending = resolveDuoRailForOwner({ metrics: null, insets, owner });
  expect(pending.panel).toEqual(layout.panel);
  expect(pending.contentReservation).toBe(layout.contentReservation);
});

test("the drawn lane sits on the resolved target, on every owner width", () => {
  for (const width of [320, 466, 673, 951, 1024]) {
    for (const right of [0, 24, 47, 84]) {
      const layout = resolveDuoRailForOwner({
        metrics: { rightBarInsets: { top: 60, right: 0, bottom: 0, left: 0 } },
        insets: { top: 0, right, bottom: 34, left: 0 },
        owner: { width, height: 700 },
        targetSize: 44,
        footerSize: 44,
      });
      expect(layout.fallback).toBe(false);
      const style = duoRailPanelStyle(layout);
      // The panel is the flush right band: its left plus width is the edge.
      expect(style.left).toBe(layout.panel.x);
      expect(style.left + style.width).toBe(width);
      // The lane padding centers the 44 pt target on the resolved first frame.
      const lane = duoRailLanePadding(layout);
      const inner = layout.panel.width - 2;
      const drawnCenter =
        layout.panel.x + 1 + lane.paddingLeft + (inner - lane.paddingLeft - lane.paddingRight) / 2;
      expect(drawnCenter).toBe(layout.centerX);
      expect(layout.first.x + layout.first.width / 2).toBe(layout.centerX);
    }
  }
});

test("a fallback panel reaches the owner edge unless a reserved frame is in the way", () => {
  const bar = { top: 60, right: 84, bottom: 0, left: 0 };
  const flush = resolve({ metrics: { rightBarInsets: bar } });
  expect(flush.fallback).toBe(true);
  expect(flush.panel.x + flush.panel.width).toBe(951);
  expect(flush.contentRight).toBe(flush.panel.x);
  // The controls stay inside the legal hit limit, so the grown panel never
  // pulls them under the system band.
  expect(flush.first.x + flush.first.width + 2).toBeLessThanOrEqual(951 - 84);
  const lane = duoRailLanePadding(flush);
  expect(lane.paddingLeft + lane.paddingRight).toBeGreaterThan(0);
  expect(duoRailPanelStyle(flush).width).toBe(flush.panel.width);

  // A division inside the span the panel would cover keeps it where it was.
  const blocked = resolve({
    metrics: {
      rightBarInsets: bar,
      reservedRegions: [{ kind: "division", x: 870, y: 0, width: 10, height: 669 }],
    },
  });
  expect(blocked.panel.x + blocked.panel.width).toBeLessThan(951);

  // A band that fits stays exactly the flush band.
  const band = resolve({});
  expect(band.fallback).toBe(false);
  expect(band.panel.x + band.panel.width).toBe(951);

  // On the left edge the panel grows to x = 0.
  const left = resolve({
    edge: "left",
    metrics: {
      safeArea: { top: 0, right: 0, bottom: 34, left: 84 },
      rightBarInsets: { top: 60, right: 0, bottom: 0, left: 84 },
    },
  });
  expect(left.panel.x).toBe(0);
  expect(left.contentLeft).toBe(left.panel.x + left.panel.width);
});

/**
 * The Devices column from build 422's real-Duo measurements (flat): the
 * Settings button ended at y 512, Favorites began at 483 (29 pt overlap), at
 * a 57 pt pitch. Four targets clear; the old five did not.
 */
test("the Devices toolbar never intersects the tab rail: flat, book, folded", () => {
  const pitchGap = 13;
  const postures = [
    {
      name: "flat",
      owner: { width: 951, height: 669 },
      safeArea: { top: 0, right: 84, bottom: 34, left: 0 },
      edge: "right",
    },
    {
      name: "book",
      owner: { width: 951, height: 669 },
      safeArea: { top: 0, right: 0, bottom: 34, left: 84 },
      edge: "left",
    },
    {
      name: "folded",
      owner: { width: 402, height: 874 },
      safeArea: { top: 47, right: 0, bottom: 34, left: 0 },
      edge: "right",
    },
  ] as const;
  for (const posture of postures) {
    const column = duoRailColumn({
      owner: posture.owner,
      safeArea: posture.safeArea,
      edge: posture.edge,
      toolbarCount: 4,
      tabCount: 3,
      gap: pitchGap,
    });
    expect(column.fits, posture.name).toBe(true);
    expect(column.toolbarFit, posture.name).toBe(4);
    // The toolbar's last target ends before the tab rail's first one starts.
    expect(column.toolbar.y + column.toolbar.height, posture.name).toBeLessThanOrEqual(
      column.tabRail.y,
    );
    expect(column.tabRail.y + column.tabRail.height, posture.name).toBeLessThanOrEqual(
      posture.owner.height,
    );
  }

  const flat = {
    owner: { width: 951, height: 669 },
    safeArea: { top: 0, right: 84, bottom: 34, left: 0 },
    tabCount: 3,
    gap: pitchGap,
  };
  expect(duoRailColumn({ ...flat, toolbarCount: 5 }).fits).toBe(false);
  expect(duoRailColumn({ ...flat, toolbarCount: 4 }).fits).toBe(true);
});
