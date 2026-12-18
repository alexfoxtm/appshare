import { expect, it } from "vite-plus/test";

import { deriveLayout } from "./layout";

const variant = (width: number, height: number) => deriveLayout({ width, height }).variant;

it("sizes the Galaxy by the Android width class", () => {
  expect(variant(360, 840)).toBe("compact");
  expect(variant(599, 900)).toBe("compact");
  expect(variant(600, 900)).toBe("medium");
  expect(variant(712, 844)).toBe("medium");
  expect(variant(839, 900)).toBe("medium");
  expect(variant(840, 900)).toBe("expanded");
  expect(variant(1000, 900)).toBe("expanded");
});

it("sizes the Galaxy by the Android height class too", () => {
  // A wide but short window stays compact until the height leaves compact.
  expect(variant(900, 479)).toBe("compact");
  expect(variant(900, 480)).toBe("expanded");
  expect(variant(600, 480)).toBe("medium");
});

it("follows the window through fold, split screen and rotation", () => {
  // Cover screen, unfolded, rotated, then a split-screen half.
  expect(variant(360, 840)).toBe("compact");
  expect(variant(712, 844)).toBe("medium");
  expect(variant(844, 712)).toBe("expanded");
  expect(variant(500, 900)).toBe("compact");
  // The same device size can land in either class depending on the window.
  expect(variant(712, 844)).not.toBe(variant(844, 712));
});
