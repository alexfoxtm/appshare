/**
 * Vectors for `mirrorLinkHealth`: every health state from measured facts, the
 * numbers shown exactly as measured, and unknown whenever no source measured.
 * Behind/Stalled appear only when a measured value proves them.
 */

import { describe, expect, it } from "vite-plus/test";

import type {
  ConnectionState,
  HostSettings,
  ShareState,
} from "../../../modules/appshare-mirror/src/index.ts";
import { mirrorLinkHealth, type MirrorLinkFacts } from "./mirrorLinkHealth.ts";

const connected: ConnectionState = {
  phase: "connected",
  macId: "mac-a",
  macName: "Studio",
};

const sharing: ShareState = {
  phase: "sharing",
  target: "screen",
  picture: { width: 1512, height: 982 },
};

const settings: HostSettings = {
  supported: true,
  bitrate: 15_000_000,
  maxFPS: 60,
  captureScale: 2,
  stream: { width: 1512, height: 982, fps: 60, mbps: 15 },
  away: null,
  pinnedBitrate: null,
  pendingBitrate: null,
  presets: [4_000_000, 15_000_000, 25_000_000],
  pinnedMaxFPS: null,
  pinnedCaptureScale: null,
  pendingMaxFPS: null,
  pendingCaptureScale: null,
  maxFPSChoices: [60, 120],
  captureScaleChoices: [2, 1],
};

const base: MirrorLinkFacts = { connection: connected, share: sharing, settings };

describe("mirrorLinkHealth", () => {
  it("rates a fresh low round trip at the stream's own rate as healthy", () => {
    const health = mirrorLinkHealth({ ...base, rttMs: 24, sampleAgeMs: 1_000 });
    expect(health).not.toBeNull();
    expect(health!.state).toBe("healthy");
    expect(health!.word).toBe("Link good");
    expect(health!.measured).toEqual(["60 fps", "RTT 24 ms"]);
    expect(health!.title).toBe("Link good · 60 fps · RTT 24 ms");
    expect(health!.behind).toBe(false);
    expect(health!.stalled).toBe(false);
  });

  it("rates a slow round trip degraded and a very slow one poor", () => {
    const slow = mirrorLinkHealth({ ...base, rttMs: 150 })!;
    expect(slow.state).toBe("degraded");
    expect(slow.word).toBe("Link slow");
    expect(slow.title).toBe("Link slow · 60 fps · RTT 150 ms");

    const poor = mirrorLinkHealth({ ...base, rttMs: 300 })!;
    expect(poor.state).toBe("poor");
    expect(poor.word).toBe("Link poor");
    expect(poor.title).toBe("Link poor · 60 fps · RTT 300 ms");
  });

  it("names a measured frame delay Behind, and rates it with its number", () => {
    const mild = mirrorLinkHealth({ ...base, behindMs: 100 })!;
    expect(mild.state).toBe("healthy");
    expect(mild.behind).toBe(false);
    expect(mild.measured).toEqual(["frame delay 100 ms", "60 fps"]);
    expect(mild.title).toBe("Link good · frame delay 100 ms · 60 fps");

    const bad = mirrorLinkHealth({ ...base, behindMs: 300 })!;
    expect(bad.state).toBe("degraded");
    expect(bad.behind).toBe(true);
    expect(bad.word).toBe("Link behind");
    expect(bad.title).toBe("Link behind · frame delay 300 ms · 60 fps");

    const worse = mirrorLinkHealth({ ...base, behindMs: 1_500 })!;
    expect(worse.state).toBe("poor");
    expect(worse.word).toBe("Link behind");
  });

  it("names a measured no-frame stretch Stalled only from its own fact", () => {
    const stalled = mirrorLinkHealth({ ...base, stalledMs: 2_500 })!;
    expect(stalled.state).toBe("poor");
    expect(stalled.stalled).toBe(true);
    expect(stalled.word).toBe("Link stalled");
    expect(stalled.title).toBe("Link stalled · no frame for 2.5 s · 60 fps");

    // Under a second a gap is frame spacing, not a stall; it is not claimed.
    const brief = mirrorLinkHealth({ ...base, stalledMs: 500 })!;
    expect(brief.stalled).toBe(false);
    expect(brief.measured).toEqual(["60 fps"]);
  });

  it("rates a low running stream by its own rate, never by the Mac's cap", () => {
    const belowCap = mirrorLinkHealth({
      ...base,
      settings: { ...settings, maxFPS: 120 },
    })!;
    // 60 fps under a 120 cap is a cap, not a fault: it stays healthy and the
    // measured rate is shown against the cap.
    expect(belowCap.state).toBe("healthy");
    expect(belowCap.measured).toEqual(["60 of 120 fps"]);

    const slow = mirrorLinkHealth({
      ...base,
      settings: { ...settings, stream: { ...settings.stream!, fps: 24 } },
    })!;
    expect(slow.state).toBe("degraded");
    expect(slow.title).toBe("Link slow · 24 of 60 fps");

    const barely = mirrorLinkHealth({
      ...base,
      settings: { ...settings, stream: { ...settings.stream!, fps: 8 } },
    })!;
    expect(barely.state).toBe("poor");
    expect(barely.title).toBe("Link poor · 8 of 60 fps");
  });

  it("stays unknown when no source measured anything", () => {
    const health = mirrorLinkHealth({ ...base, settings: null })!;
    expect(health.state).toBe("unknown");
    expect(health.word).toBe("Link quality unknown");
    expect(health.measured).toEqual([]);
    expect(health.title).toBe("Link quality unknown");
  });

  it.each([
    { field: "behindMs", ms: 999.6, expected: "frame delay 1 s" },
    { field: "behindMs", ms: 59_960, expected: "frame delay 1 min" },
    { field: "behindMs", ms: 3_599_999, expected: "frame delay 1 h" },
    { field: "behindMs", ms: 999.4, expected: "frame delay 999 ms" },
    { field: "behindMs", ms: 59_940, expected: "frame delay 59.9 s" },
    { field: "stalledMs", ms: 59_960, expected: "no frame for 1 min" },
    { field: "stalledMs", ms: 3_599_999, expected: "no frame for 1 h" },
  ] satisfies ReadonlyArray<{
    field: "behindMs" | "stalledMs";
    ms: number;
    expected: string;
  }>)("$field $ms ms reads $expected", ({ field, ms, expected }) => {
    const health = mirrorLinkHealth({ ...base, [field]: ms })!;
    expect(health.measured[0]).toBe(expected);
  });

  it("shows an old round-trip sample as old and never ranks it", () => {
    const health = mirrorLinkHealth({ ...base, rttMs: 24, sampleAgeMs: 120_000 })!;
    // The stale sample cannot outrank the stream that is running now.
    expect(health.state).toBe("healthy");
    expect(health.title).toBe("Link good · 60 fps · RTT 24 ms (2 min old)");

    const onlyStale = mirrorLinkHealth({
      ...base,
      settings: null,
      rttMs: 24,
      sampleAgeMs: 120_000,
    })!;
    expect(onlyStale.state).toBe("unknown");
    expect(onlyStale.title).toBe("Link quality unknown · RTT 24 ms (2 min old)");
  });

  it("ignores values a source could not have measured", () => {
    const health = mirrorLinkHealth({
      ...base,
      settings: { ...settings, stream: { ...settings.stream!, fps: Number.NaN } },
      rttMs: -5,
      behindMs: Number.POSITIVE_INFINITY,
    })!;
    expect(health.state).toBe("unknown");
    expect(health.measured).toEqual([]);
  });

  it("draws no note without a live sharing picture", () => {
    expect(mirrorLinkHealth({ ...base, connection: null })).toBeNull();
    expect(mirrorLinkHealth({ ...base, connection: { phase: "idle" } })).toBeNull();
    expect(
      mirrorLinkHealth({
        ...base,
        connection: { phase: "reconnecting", macId: "mac-a", attempt: 2 },
      }),
    ).toBeNull();
    expect(
      mirrorLinkHealth({
        ...base,
        connection: { phase: "closed", macId: "mac-a", reason: "timeout" },
      }),
    ).toBeNull();
    expect(mirrorLinkHealth({ ...base, share: null })).toBeNull();
    expect(
      mirrorLinkHealth({ ...base, share: { phase: "starting", target: "screen" } }),
    ).toBeNull();
    expect(mirrorLinkHealth({ ...base, share: { phase: "ended", reason: "stopped" } })).toBeNull();
  });
});
