import { expect, it } from "vite-plus/test";

import {
  MATERIAL_NAVIGATION_RAIL_MIN_WIDTH,
  resolveAndroidFloatingTabs,
  resolveAndroidNavigationLayout,
  resolveAndroidNavigationStyle,
} from "./androidNavigationStyle";

it("defaults to One UI on Samsung and when the preview flag is on", () => {
  expect(resolveAndroidNavigationStyle(undefined, "samsung", false)).toBe("one-ui");
  expect(resolveAndroidNavigationStyle(undefined, "Samsung", false)).toBe("one-ui");
  expect(resolveAndroidNavigationStyle(undefined, "Google", true)).toBe("one-ui");
});

it("defaults to Material elsewhere and honors a stored choice", () => {
  expect(resolveAndroidNavigationStyle(undefined, "Google", false)).toBe("material");
  expect(resolveAndroidNavigationStyle(undefined, null, false)).toBe("material");
  expect(resolveAndroidNavigationStyle("material", "samsung", true)).toBe("material");
  expect(resolveAndroidNavigationStyle("one-ui", "Google", false)).toBe("one-ui");
});

it("floats the tabs only for One UI on Android", () => {
  expect(resolveAndroidFloatingTabs("android", "one-ui")).toBe(true);
  expect(resolveAndroidFloatingTabs("android", "material")).toBe(false);
  expect(resolveAndroidFloatingTabs("ios", "one-ui")).toBe(false);
  expect(resolveAndroidFloatingTabs("web", "one-ui")).toBe(false);
});

it("keeps the One UI pill at every width and folds Material to a rail when wide", () => {
  expect(resolveAndroidNavigationLayout(360, "one-ui")).toBe("one-ui-floating");
  expect(resolveAndroidNavigationLayout(900, "one-ui")).toBe("one-ui-floating");
  expect(resolveAndroidNavigationLayout(360, "material")).toBe("material-bar");
  expect(resolveAndroidNavigationLayout(MATERIAL_NAVIGATION_RAIL_MIN_WIDTH - 1, "material")).toBe(
    "material-bar",
  );
  expect(resolveAndroidNavigationLayout(MATERIAL_NAVIGATION_RAIL_MIN_WIDTH, "material")).toBe(
    "material-rail",
  );
});
