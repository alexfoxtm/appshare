import { expect, it } from "vite-plus/test";

import {
  FLOATING_NAVIGATION,
  floatingNavigationBarWidth,
  floatingNavigationMaxHeight,
  floatingNavigationMetrics,
  NAVIGATION_RAIL_WIDTH,
  navigationRailFits,
  resolveNavigationContentClearance,
} from "./floatingNavigationMetrics";

it("keeps four 48dp targets reachable at every pane width", () => {
  for (const paneWidth of [196, 200, 240, 260, 320, 400, 600, 900]) {
    const metrics = floatingNavigationMetrics({ count: 4, scale: 1, fabSize: 56, paneWidth });
    expect(metrics.pillWidth).toBeGreaterThan(0);
    expect(metrics.pillWidth).toBeLessThanOrEqual(paneWidth);
    // Padding and the 1dp border on each side sit outside the four targets.
    expect((metrics.pillWidth - 2 * metrics.pillPadding - 2) / 4).toBeGreaterThanOrEqual(48);
    if (!metrics.stacked) {
      expect(metrics.pillWidth + FLOATING_NAVIGATION.gap + 56).toBeLessThanOrEqual(
        paneWidth + 0.001,
      );
    }
  }
});

it("stacks the compose button above the tabs instead of shrinking them", () => {
  expect(floatingNavigationMetrics({ count: 4, scale: 1, fabSize: 56, paneWidth: 240 })).toEqual({
    stacked: true,
    pillPadding: 0,
    pillWidth: 240,
    height: 56,
    composeSize: 56,
    gap: FLOATING_NAVIGATION.gap,
  });

  const row = floatingNavigationMetrics({ count: 4, scale: 1, fabSize: 56, paneWidth: 320 });
  expect(row.stacked).toBe(false);
  expect(row.pillPadding).toBe(4);
  expect(row.pillWidth).toBe(252);
});

it("compacts to the 48dp floor instead of stacking over the header", () => {
  // A 300 x 240dp cover display with 24/48dp insets and 22pt text: the pane is
  // 284dp and the compose button would be 77dp.
  const maxHeight = floatingNavigationMaxHeight({ height: 240, topInset: 24, bottomInset: 48 });
  expect(maxHeight).toBe(114);

  const row = floatingNavigationMetrics({
    count: 4,
    scale: 1.375,
    fabSize: 77,
    paneWidth: 284,
    maxHeight,
  });
  expect(row).toEqual({
    stacked: false,
    pillPadding: 4,
    pillWidth: 224,
    height: 56,
    composeSize: 48,
    gap: FLOATING_NAVIGATION.gap,
  });

  // A narrower pane still stacks, but with an 8dp gap and 48dp targets.
  const stacked = floatingNavigationMetrics({
    count: 4,
    scale: 1.375,
    fabSize: 77,
    paneWidth: 244,
    maxHeight,
  });
  expect(stacked).toEqual({
    stacked: true,
    pillPadding: 0,
    pillWidth: 244,
    height: 48,
    composeSize: 48,
    gap: 8,
  });
  expect(stacked.composeSize + stacked.gap + stacked.height).toBeLessThanOrEqual(maxHeight);
  // The scroll clearance reserves exactly the chrome that is drawn.
  expect(
    resolveNavigationContentClearance({
      layout: "one-ui-floating",
      bottomInset: 48,
      fabSize: stacked.composeSize,
      pillHeight: stacked.height,
      stacked: stacked.stacked,
      gap: stacked.gap,
    }),
  ).toBe(
    stacked.composeSize +
      stacked.gap +
      stacked.height +
      FLOATING_NAVIGATION.bottom +
      FLOATING_NAVIGATION.shadow +
      48,
  );

  // Without a bound the natural stack is unchanged.
  expect(
    floatingNavigationMetrics({ count: 4, scale: 1.375, fabSize: 77, paneWidth: 284 }),
  ).toMatchObject({ stacked: true, composeSize: 77, height: 77 });
});

it("caps the pill at four 72dp slots and adapts while space is tight", () => {
  expect(floatingNavigationMetrics({ count: 4, scale: 1, fabSize: 56, paneWidth: 900 })).toEqual({
    stacked: false,
    pillPadding: 4,
    height: 56,
    pillWidth: 288,
    composeSize: 56,
    gap: FLOATING_NAVIGATION.gap,
  });

  expect(
    floatingNavigationMetrics({ count: 4, scale: 1.5, fabSize: 56, paneWidth: 900 }).pillWidth,
  ).toBe(432);
});

it("keeps the rail only when every labelled destination fits", () => {
  expect(
    navigationRailFits({ count: 4, scale: 1, height: 844, topInset: 24, bottomInset: 16 }),
  ).toBe(true);
  // A 712 x 240 split leaves 200dp after the bars: not four labelled rows.
  expect(
    navigationRailFits({ count: 4, scale: 1, height: 240, topInset: 24, bottomInset: 16 }),
  ).toBe(false);
  // Large text needs more room, so a medium split also falls back to the bar.
  expect(
    navigationRailFits({ count: 4, scale: 2, height: 380, topInset: 24, bottomInset: 16 }),
  ).toBe(false);
  expect(
    navigationRailFits({ count: 4, scale: 2, height: 800, topInset: 24, bottomInset: 16 }),
  ).toBe(true);
});

it("narrows the pane by both safe-area edges", () => {
  expect(floatingNavigationBarWidth(400, 0)).toBe(384);
  expect(floatingNavigationBarWidth(400, 16)).toBe(384);
  expect(floatingNavigationBarWidth(400, 48)).toBe(352);
  expect(floatingNavigationBarWidth(400, 48, 24)).toBe(328);
});

it("reserves the pill or FAB height plus the gesture inset", () => {
  expect(NAVIGATION_RAIL_WIDTH).toBe(72);
  const oneUi = resolveNavigationContentClearance({
    layout: "one-ui-floating",
    bottomInset: 24,
    fabSize: 56,
    pillHeight: 56,
  });
  expect(oneUi).toBe(56 + FLOATING_NAVIGATION.bottom + FLOATING_NAVIGATION.shadow + 24);

  const stacked = resolveNavigationContentClearance({
    layout: "one-ui-floating",
    bottomInset: 24,
    fabSize: 56,
    pillHeight: 56,
    stacked: true,
  });
  expect(stacked).toBe(
    56 +
      FLOATING_NAVIGATION.gap +
      56 +
      FLOATING_NAVIGATION.bottom +
      FLOATING_NAVIGATION.shadow +
      24,
  );

  const bar = resolveNavigationContentClearance({
    layout: "material-bar",
    bottomInset: 24,
    fabSize: 56,
    pillHeight: 56,
  });
  // The bar is in flow, so only the FAB and its margin eat into the content.
  expect(bar).toBe(56 + 32);

  const rail = resolveNavigationContentClearance({
    layout: "material-rail",
    bottomInset: 24,
    fabSize: 56,
    pillHeight: 56,
  });
  // The rail leaves the gesture area to the FAB.
  expect(rail).toBe(bar + 24);
});
