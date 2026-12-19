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
  qualityFieldChoices,
  qualityFieldCurrentReason,
  qualityFieldName,
  qualityFieldSelection,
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
  pinnedMaxFPS: null,
  pinnedCaptureScale: null,
  pendingMaxFPS: null,
  pendingCaptureScale: null,
  maxFPSChoices: [60, 120],
  captureScaleChoices: [2, 1],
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
  // A rate that rounds to a whole megabit never keeps a trailing ".0".
  expect(mbps(12_000_001)).toBe("12");
  expect(mbps(149_999_999)).toBe("150");
  expect(mbps(999_999)).toBe("1");
  expect(qualityName(12_000_001)).toBe("12 Mbps");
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
    qualityChangeNote({
      field: "bitrate",
      requested: 150_000_000,
      applied: true,
      settings: supported,
    }),
  ).toBeNull();
  expect(
    qualityChangeNote({
      field: "bitrate",
      requested: 150_000_000,
      applied: false,
      settings: { ...supported, bitrate: 25_000_000 },
    }),
  ).toBe("The Mac kept High; Extreme is not supported.");
});

it("offers each field's own choices and names its values", () => {
  expect(qualityFieldName("maxFPS", 120)).toBe("120 fps");
  expect(qualityFieldName("captureScale", 2)).toBe("Retina");
  expect(qualityFieldName("captureScale", 1)).toBe("Standard");
  expect(qualityFieldName("captureScale", 1.5)).toBe("150%");
  expect(qualityFieldChoices(supported, "maxFPS")).toEqual([60, 120]);
  expect(qualityFieldChoices(supported, "captureScale")).toEqual([2, 1]);
  expect(qualityFieldChoices(supported, "bitrate")).toEqual([
    4_000_000, 15_000_000, 25_000_000, 150_000_000,
  ]);
  expect(qualityFieldChoices({ supported: false }, "maxFPS")).toEqual([]);
});

it("selects the pin, else the remembered pick, else Auto", () => {
  expect(qualityFieldSelection(supported, "maxFPS")).toBe("auto");
  expect(qualityFieldSelection(supported, "maxFPS", 120)).toBe(120);
  // A remembered value the Mac no longer offers is not a selection.
  expect(qualityFieldSelection({ ...supported, maxFPSChoices: [60] }, "maxFPS", 120)).toBe("auto");
  expect(qualityFieldSelection({ ...supported, pinnedMaxFPS: 60 }, "maxFPS", 120)).toBe(60);
});

it("explains a running value that has no choice row", () => {
  expect(qualityFieldCurrentReason(supported, "maxFPS")).toBeNull();
  expect(
    qualityFieldCurrentReason({ ...supported, maxFPS: 90, maxFPSChoices: [60, 120] }, "maxFPS"),
  ).toBe("The Mac runs 90 fps, which is not one of its choices.");
});

it("names the refused frame rate and the one kept", () => {
  expect(
    qualityChangeNote({
      field: "maxFPS",
      requested: 120,
      applied: false,
      settings: { ...supported, maxFPS: 60 },
    }),
  ).toBe("The Mac kept 60 fps; 120 fps is not supported.");
});
