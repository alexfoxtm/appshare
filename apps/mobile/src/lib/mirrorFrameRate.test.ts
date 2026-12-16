import { describe, expect, it } from "@effect/vitest";

import {
  DEFAULT_MIRROR_FRAME_RATE,
  isMirrorFrameRate,
  MIRROR_FRAME_RATE_CHOICES,
  mirrorFrameRateCap,
  mirrorFrameRateProp,
  normalizeMirrorFrameRate,
} from "./mirrorFrameRate";

describe("mirrorFrameRate", () => {
  it("accepts exactly the offered choices", () => {
    for (const choice of MIRROR_FRAME_RATE_CHOICES) expect(isMirrorFrameRate(choice)).toBe(true);
    for (const value of [undefined, null, 0, 24, 90, "60", "120", "auto ", "", {}, []]) {
      expect(isMirrorFrameRate(value)).toBe(false);
    }
  });

  it("normalizes anything invalid to Auto", () => {
    for (const choice of MIRROR_FRAME_RATE_CHOICES) {
      expect(normalizeMirrorFrameRate(choice)).toBe(choice);
    }
    expect(DEFAULT_MIRROR_FRAME_RATE).toBe("auto");
    expect(normalizeMirrorFrameRate("60")).toBe("auto");
    expect(normalizeMirrorFrameRate(undefined)).toBe("auto");
    expect(normalizeMirrorFrameRate(144)).toBe("auto");
    expect(normalizeMirrorFrameRate(null)).toBe("auto");
  });

  it("maps Auto to no cap and a choice to its own rate", () => {
    expect(mirrorFrameRateCap(undefined)).toBe(0);
    expect(mirrorFrameRateCap("auto")).toBe(0);
    expect(mirrorFrameRateCap(30)).toBe(30);
    expect(mirrorFrameRateCap(60)).toBe(60);
    expect(mirrorFrameRateCap(120)).toBe(120);
  });

  it("sends no rate prop until preferences are known", () => {
    for (const value of [undefined, "auto", 30, 60, 120] as const) {
      expect(mirrorFrameRateProp(value, false)).toBeUndefined();
    }
  });

  it("keeps Auto as zero and a choice as its rate once known", () => {
    expect(mirrorFrameRateProp(undefined, true)).toBe(0);
    expect(mirrorFrameRateProp("auto", true)).toBe(0);
    expect(mirrorFrameRateProp(30, true)).toBe(30);
    expect(mirrorFrameRateProp(60, true)).toBe(60);
    expect(mirrorFrameRateProp(120, true)).toBe(120);
  });
});
