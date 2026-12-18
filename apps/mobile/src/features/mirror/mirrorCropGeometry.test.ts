/**
 * Vectors for the crop minimap: when a picture counts as cropped, where the
 * map sits, and the window rectangle inside it.
 */

import { describe, expect, test } from "vite-plus/test";

import type { MirrorRect } from "./mirrorLayout.ts";
import {
  cropMapHint,
  cropMapSize,
  cropMapWindow,
  deriveCropMapRect,
  isPictureCropped,
  MIRROR_CROP_MAP_MAX,
} from "./mirrorCropGeometry.ts";

const picture: MirrorRect = { x: 0, y: 100, width: 400, height: 300 };
const whole = { x: 0, y: 0, width: 1, height: 1 };

describe("isPictureCropped", () => {
  test("the whole frame and an empty one are not crops", () => {
    expect(isPictureCropped(whole)).toBe(false);
    expect(isPictureCropped({ x: 0, y: 0, width: 0, height: 0 })).toBe(false);
    // A sub-pixel remainder from floating point is still the whole frame.
    expect(isPictureCropped({ x: 0, y: 0, width: 1, height: 0.9995 })).toBe(false);
  });

  test("a cut on either axis is a crop", () => {
    expect(isPictureCropped({ x: 0.2, y: 0, width: 0.6, height: 1 })).toBe(true);
    expect(isPictureCropped({ x: 0, y: 0.1, width: 1, height: 0.8 })).toBe(true);
    expect(isPictureCropped({ x: 0.1, y: 0.1, width: 0.8, height: 0.8 })).toBe(true);
  });
});

describe("cropMapHint", () => {
  test("promises a one-finger pan only in iOS Direct Touch", () => {
    expect(cropMapHint({ platform: "ios", inputMode: "directTouch" })).toBe("drag");
    // Trackpad's first finger is the Mac pointer, not a pan.
    expect(cropMapHint({ platform: "ios", inputMode: "touchpad" })).toBeNull();
    // An unknown mode on iOS still reads as Direct Touch, the default.
    expect(cropMapHint({ platform: "ios" })).toBe("drag");
    expect(cropMapHint({ platform: "android" })).toBe("twoFingers");
    // Android Touchpad's two fingers scroll the Mac; panBy is never reached.
    expect(cropMapHint({ platform: "android", inputMode: "touchpad" })).toBeNull();
  });
});

describe("cropMapSize", () => {
  test("keeps the frame's shape inside the maximum box", () => {
    const wide = cropMapSize({ width: 1600, height: 1000 });
    expect(wide.height).toBeLessThanOrEqual(MIRROR_CROP_MAP_MAX.height);
    expect(wide.width / wide.height).toBeCloseTo(1.6, 6);
    const tall = cropMapSize({ width: 1000, height: 1600 });
    expect(tall.width).toBeLessThanOrEqual(MIRROR_CROP_MAP_MAX.width);
    expect(tall.width / tall.height).toBeCloseTo(0.625, 6);
    // An undrawable picture reads as the full box, never NaN.
    expect(cropMapSize({ width: 0, height: 0 })).toEqual(MIRROR_CROP_MAP_MAX);
  });
});

describe("deriveCropMapRect", () => {
  test("a free slot puts the map top right, off the zoom chip", () => {
    const size = { width: 68, height: 42 };
    const rect = deriveCropMapRect({ picture, size })!;
    expect(rect).toMatchObject({
      x: picture.x + picture.width - 12 - size.width,
      y: picture.y + 12,
      width: size.width,
      height: size.height,
    });
  });

  test("an avoid box moves it to the next free corner", () => {
    const size = { width: 68, height: 42 };
    const avoid: MirrorRect = {
      x: picture.x + picture.width - 12 - size.width,
      y: picture.y + 12,
      width: size.width,
      height: size.height,
    };
    const rect = deriveCropMapRect({ picture, size, avoid: [avoid] })!;
    expect(rect).toMatchObject({
      x: picture.x + picture.width - 12 - size.width,
      y: picture.y + picture.height - 12 - size.height,
    });
  });

  test("no room draws no map", () => {
    expect(
      deriveCropMapRect({
        picture: { x: 0, y: 0, width: 10, height: 10 },
        size: { width: 68, height: 42 },
      }),
    ).toBeNull();
  });
});

describe("cropMapWindow", () => {
  test("maps the visible fraction into the map", () => {
    const map = { x: 10, y: 20, width: 68, height: 42 };
    expect(cropMapWindow({ map, visible: { x: 0.25, y: 0.5, width: 0.5, height: 0.25 } })).toEqual({
      x: 17,
      y: 21,
      width: 34,
      height: 10.5,
    });
  });
});
