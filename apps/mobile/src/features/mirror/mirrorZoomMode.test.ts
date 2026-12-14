import { expect, test } from "vite-plus/test";

import { zoomSwitchMode } from "./mirrorZoomMode.ts";

test("selects exactly one option across the zoom range", () => {
  const cases = [
    { zoom: 1, coverZoom: 2, expected: "fit" },
    // Between fit and cover a letterbox band remains: still Fit.
    { zoom: 1.5, coverZoom: 2, expected: "fit" },
    { zoom: 1.999, coverZoom: 2, expected: "fit" },
    { zoom: 2, coverZoom: 2, expected: "fill" },
    // Pinched past cover: filled with cropping.
    { zoom: 3, coverZoom: 2, expected: "fill" },
    // A same-shape picture: fit and cover are the same state.
    { zoom: 1, coverZoom: 1, expected: "fit" },
    { zoom: 1.5, coverZoom: 1, expected: "fill" },
  ] as const;
  for (const { zoom, coverZoom, expected } of cases) {
    expect(zoomSwitchMode({ zoom, coverZoom }), `${zoom}/${coverZoom}`).toBe(expected);
  }
});

test("never returns nothing for a degenerate viewport", () => {
  expect(zoomSwitchMode({ zoom: Number.NaN, coverZoom: Number.NaN })).toBe("fit");
  expect(zoomSwitchMode({ zoom: 2, coverZoom: 0 })).toBe("fill");
  expect(zoomSwitchMode({ zoom: 0.5, coverZoom: 2 })).toBe("fit");
});
