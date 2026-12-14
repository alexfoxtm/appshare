/**
 * The Quality section's model: names come from the Mac's presets, an unknown
 * bitrate keeps its own rate, and only the Mac's state decides what is
 * selected. No picture or display value is quality.
 */

import { expect, it } from "vite-plus/test";

import type { HostSettings } from "../../../modules/appshare-mirror/src/index.ts";
import {
  mbps,
  qualityChangeNote,
  qualityName,
  qualityPresets,
  qualitySelection,
  qualitySummary,
  qualityTitle,
} from "./mirrorQuality.ts";

const supported: HostSettings = {
  supported: true,
  bitrate: 15_000_000,
  maxFPS: 60,
  captureScale: 2,
  stream: { width: 1512, height: 982, fps: 60, mbps: 15 },
  away: null,
  pinnedBitrate: null,
  pendingBitrate: null,
  presets: [150_000_000, 4_000_000, 25_000_000, 15_000_000],
};

it("names the Mac's presets and keeps any other bitrate as its rate", () => {
  expect(qualityName(4_000_000)).toBe("Low");
  expect(qualityName(15_000_000)).toBe("Balanced");
  expect(qualityName(150_000_000)).toBe("Extreme");
  expect(qualityName(12_000_000)).toBe("12 Mbps");
  expect(qualityName(8_500_000)).toBe("8.5 Mbps");
  expect(qualityTitle(25_000_000)).toBe("High · 25 Mbps");
  expect(mbps(150_000_000)).toBe("150");
  expect(mbps(8_500_000)).toBe("8.5");
});

it("offers exactly the supported presets, ascending and deduplicated", () => {
  expect(qualityPresets(supported)).toEqual([4_000_000, 15_000_000, 25_000_000, 150_000_000]);
  expect(qualityPresets({ supported: false })).toEqual([]);
});

it("selects Auto until this device pins a preset", () => {
  expect(qualitySelection(supported)).toBe("auto");
  expect(qualitySelection({ ...supported, pinnedBitrate: 25_000_000 })).toBe(25_000_000);
  expect(qualitySelection({ supported: false })).toBe("auto");
});

it("summarizes the Mac's target and the running stream, never a display", () => {
  expect(qualitySummary({ supported: false })).toBeNull();
  expect(qualitySummary(supported)).toEqual({
    current: "Balanced · 15 Mbps",
    running: "1512×982 at 60 fps · 15 Mbps",
    away: null,
  });
  expect(
    qualitySummary({
      ...supported,
      stream: null,
      away: {
        homeBitrate: 15_000_000,
        awayBitrate: 4_000_000,
        thisConnectionAway: true,
        awayRunning: true,
      },
    }),
  ).toEqual({
    current: "Balanced · 15 Mbps",
    running: null,
    away: "Away from home: this sets the away quality (Low · 4 Mbps).",
  });
});

it("says which preset the Mac kept when it declines a change", () => {
  expect(
    qualityChangeNote({ requested: 150_000_000, applied: true, settings: supported }),
  ).toBeNull();
  expect(
    qualityChangeNote({
      requested: 150_000_000,
      applied: false,
      settings: { ...supported, bitrate: 25_000_000 },
    }),
  ).toBe("The Mac kept High; Extreme is not supported.");
});
