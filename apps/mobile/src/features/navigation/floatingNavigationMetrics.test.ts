import { expect, it } from "vite-plus/test";

import {
  FLOATING_NAVIGATION,
  floatingNavigationBarWidth,
  floatingNavigationMetrics,
  NAVIGATION_RAIL_WIDTH,
  resolveNavigationContentClearance,
} from "./floatingNavigationMetrics";

it("keeps the pill and compose inside the pane at every width", () => {
  for (const paneWidth of [200, 260, 320, 400, 600, 900]) {
    const metrics = floatingNavigationMetrics({ count: 4, scale: 1, fabSize: 56, paneWidth });
    expect(metrics.height).toBeGreaterThanOrEqual(48);
    expect(metrics.height).toBeLessThanOrEqual(56);
    expect(metrics.pillWidth).toBeGreaterThan(0);
    expect(
      metrics.pillWidth + 2 * FLOATING_NAVIGATION.edge + FLOATING_NAVIGATION.gap + metrics.height,
    ).toBeLessThanOrEqual(paneWidth + 0.001);
  }
});

it("caps the pill at four 72dp slots and adapts while space is tight", () => {
  expect(floatingNavigationMetrics({ count: 4, scale: 1, fabSize: 56, paneWidth: 900 })).toEqual({
    height: 56,
    pillWidth: 288,
  });

  const tight = floatingNavigationMetrics({ count: 4, scale: 1, fabSize: 56, paneWidth: 300 });
  expect(tight.height).toBeCloseTo((300 - 44) / 5);
  expect(tight.pillWidth).toBeCloseTo(300 - 44 - tight.height);

  expect(
    floatingNavigationMetrics({ count: 4, scale: 1.5, fabSize: 56, paneWidth: 900 }).pillWidth,
  ).toBe(432);
});

it("narrows the pane by the left inset beyond the floating edge", () => {
  expect(floatingNavigationBarWidth(400, 0)).toBe(400);
  expect(floatingNavigationBarWidth(400, 16)).toBe(400);
  expect(floatingNavigationBarWidth(400, 48)).toBe(368);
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
