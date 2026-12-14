/**
 * The Quality section's pure model: names for the Mac's bitrates, what is
 * selected, and the honest lines about what runs. The Mac's kind 16 state is
 * the only quality state; Fit/Fill, zoom and the picture's size are not
 * quality and have no row.
 */

import type { HostSettings } from "../../../modules/appshare-mirror/src/index.ts";

/**
 * The preset names the Mac uses, by raw bitrate per 60 fps
 * (`QualityPreset`). A value not listed is still shown by its rate, never
 * renamed to a preset it is not.
 */
const PRESET_NAMES: Readonly<Record<number, string>> = {
  4_000_000: "Low",
  8_000_000: "Efficient",
  15_000_000: "Balanced",
  25_000_000: "High",
  40_000_000: "Pro",
  80_000_000: "Ultra",
  150_000_000: "Extreme",
};

/** "15", or "8.5" for a bitrate that is not whole megabits. */
export function mbps(bitrate: number): string {
  return bitrate % 1_000_000 === 0 ? String(bitrate / 1_000_000) : (bitrate / 1_000_000).toFixed(1);
}

/** A preset's name, or "12 Mbps" for a value set by hand on the Mac. */
export function qualityName(bitrate: number): string {
  return PRESET_NAMES[bitrate] ?? `${mbps(bitrate)} Mbps`;
}

/** "Balanced · 15 Mbps"; a bitrate set by hand is already its rate: "12 Mbps". */
export function qualityTitle(bitrate: number): string {
  const name = qualityName(bitrate);
  return name === `${mbps(bitrate)} Mbps` ? name : `${name} · ${mbps(bitrate)} Mbps`;
}

export type QualitySelection = "auto" | number;

/** Auto while this device pinned nothing; the pinned preset once it did. */
export function qualitySelection(settings: HostSettings): QualitySelection {
  if (!settings.supported) return "auto";
  return settings.pinnedBitrate ?? "auto";
}

/**
 * The manual presets to offer: exactly the ones this build and Mac speak
 * (`presets`), in ascending order, deduplicated. An unknown current bitrate
 * is not among them; it is shown by its rate in [qualitySummary].
 */
export function qualityPresets(settings: HostSettings): readonly number[] {
  if (!settings.supported) return [];
  return [...new Set(settings.presets)].sort((a, b) => a - b);
}

export type QualitySummary = {
  /** The Mac's target quality, with its rate. */
  readonly current: string;
  /** What the encoder runs, once the Mac reports it. */
  readonly running: string | null;
  /** Which quality this connection's pick sets, away from home. */
  readonly away: string | null;
};

export function qualitySummary(settings: HostSettings): QualitySummary | null {
  if (!settings.supported) return null;
  const stream = settings.stream;
  return {
    current: qualityTitle(settings.bitrate),
    running:
      stream === null
        ? null
        : `${stream.width}×${stream.height} at ${stream.fps} fps · ${stream.mbps} Mbps`,
    away: settings.away?.thisConnectionAway
      ? `Away from home: this sets the away quality (${qualityTitle(settings.away.awayBitrate)}).`
      : null,
  };
}

/**
 * What a resolved change means for the person, or null when it landed.
 * A refusal keeps the previous working preset: the Mac's answer says which.
 */
export function qualityChangeNote(change: {
  readonly requested: number;
  readonly applied: boolean;
  readonly settings: HostSettings;
}): string | null {
  if (change.applied) return null;
  const kept = change.settings.supported
    ? qualityName(change.settings.bitrate)
    : qualityName(change.requested);
  return `The Mac kept ${kept}; ${qualityName(change.requested)} is not supported.`;
}
