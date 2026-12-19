/**
 * The Quality section's pure model: names for the Mac's bitrates, what is
 * selected, and the honest lines about what runs. The Mac's kind 16 state is
 * the only quality state; Fit/Fill, zoom and the picture's size are not
 * quality and have no row.
 */

import { msg, type Msg } from "gt-react-native";

import type {
  HostSettings,
  QualityChange,
  QualityField,
} from "../../../modules/appshare-mirror/src/index.ts";
import { m, type MessageResolver } from "../../i18n/messages";

/**
 * The preset names the Mac uses, by raw bitrate per 60 fps
 * (`QualityPreset`). A value not listed is still shown by its rate, never
 * renamed to a preset it is not.
 */
const PRESET_NAMES: Readonly<Record<number, string | Msg>> = {
  4_000_000: msg`Low`,
  8_000_000: msg`Efficient`,
  15_000_000: msg`Balanced`,
  25_000_000: msg`High`,
  40_000_000: msg`Pro`,
  80_000_000: msg`Ultra`,
  150_000_000: msg`Extreme`,
};

/** The Mac's names for its two capture scales; any other value is a percentage. */
const CAPTURE_SCALE_NAMES: Readonly<Record<number, string | Msg>> = {
  2: msg`Retina`,
  1: msg`Standard`,
};

/** "15", or "8.5" for a bitrate that is not whole megabits. */
export function mbps(bitrate: number): string {
  const rate = (bitrate / 1_000_000).toFixed(1);
  return rate.endsWith(".0") ? rate.slice(0, -2) : rate;
}

/** A preset's name, or "12 Mbps" for a value set by hand on the Mac. */
export function qualityName(bitrate: number, resolve: MessageResolver = m): string {
  const preset = PRESET_NAMES[bitrate];
  // oxlint-disable-next-line t3code/no-untranslated-copy -- Mbps is a unit
  return preset === undefined ? `${mbps(bitrate)} Mbps` : resolve(preset);
}

/** "Balanced · 15 Mbps"; a bitrate set by hand is already its rate: "12 Mbps". */
export function qualityTitle(bitrate: number, resolve: MessageResolver = m): string {
  const name = qualityName(bitrate, resolve);
  return PRESET_NAMES[bitrate] === undefined
    ? name
    : resolve(msg`${{ name }} · ${{ rate: mbps(bitrate) }} Mbps`);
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

/** "60 fps". */
export function maxFPSName(fps: number): string {
  return `${fps} fps`;
}

/** "Retina", "Standard", or "150%" for a scale the Mac does not name. */
export function captureScaleName(scale: number, resolve: MessageResolver = m): string {
  const name = CAPTURE_SCALE_NAMES[scale];
  return name === undefined ? `${Math.round(scale * 100)}%` : resolve(name);
}

/** One field's value with its unit and name. */
export function qualityFieldName(
  field: QualityField,
  value: number,
  resolve: MessageResolver = m,
): string {
  switch (field) {
    case "maxFPS":
      return maxFPSName(value);
    case "bitrate":
      return qualityName(value, resolve);
    case "captureScale":
      return captureScaleName(value, resolve);
  }
}

/** The Mac's current value of one field, or null before it sends settings. */
export function qualityFieldValue(settings: HostSettings, field: QualityField): number | null {
  if (!settings.supported) return null;
  switch (field) {
    case "maxFPS":
      return settings.maxFPS;
    case "bitrate":
      return settings.bitrate;
    case "captureScale":
      return settings.captureScale;
  }
}

/** The value this device pinned for one field, or null while Auto. */
export function qualityFieldPinned(settings: HostSettings, field: QualityField): number | null {
  if (!settings.supported) return null;
  switch (field) {
    case "maxFPS":
      return settings.pinnedMaxFPS;
    case "bitrate":
      return settings.pinnedBitrate;
    case "captureScale":
      return settings.pinnedCaptureScale;
  }
}

/** The value of one field waiting for its readback, or null when none waits. */
export function qualityFieldPending(settings: HostSettings, field: QualityField): number | null {
  if (!settings.supported) return null;
  switch (field) {
    case "maxFPS":
      return settings.pendingMaxFPS;
    case "bitrate":
      return settings.pendingBitrate;
    case "captureScale":
      return settings.pendingCaptureScale;
  }
}

/**
 * The manual values to offer for one field: exactly the ones this Mac and
 * build speak. Bitrate ascends; frame rates ascend; capture scales keep the
 * Mac's own order (Retina, then Standard).
 */
export function qualityFieldChoices(
  settings: HostSettings,
  field: QualityField,
): readonly number[] {
  if (!settings.supported) return [];
  switch (field) {
    case "maxFPS":
      return [...new Set(settings.maxFPSChoices)].sort((a, b) => a - b);
    case "bitrate":
      return qualityPresets(settings);
    case "captureScale":
      return [...new Set(settings.captureScaleChoices)];
  }
}

export type QualityFieldSelection = "auto" | number;

/**
 * What one row shows selected: this connection's pin, else the value this
 * device remembered (a preselection, never sent), else Auto.
 */
export function qualityFieldSelection(
  settings: HostSettings,
  field: QualityField,
  remembered?: number | null,
): QualityFieldSelection {
  const pinned = qualityFieldPinned(settings, field);
  if (pinned !== null) return pinned;
  if (remembered != null && qualityFieldChoices(settings, field).includes(remembered)) {
    return remembered;
  }
  return "auto";
}

/** Why the Mac's running value has no row of its own, or null when it has one. */
export function qualityFieldCurrentReason(
  settings: HostSettings,
  field: QualityField,
  resolve: MessageResolver = m,
): string | null {
  const current = qualityFieldValue(settings, field);
  if (current === null || qualityFieldChoices(settings, field).includes(current)) return null;
  return resolve(
    msg`The Mac runs ${{ name: qualityFieldName(field, current, resolve) }}, which is not one of its choices.`,
  );
}

export type QualitySummary = {
  /** The Mac's target quality, with its rate. */
  readonly current: string;
  /** What the encoder runs, once the Mac reports it. */
  readonly running: string | null;
  /** Which quality this connection's pick sets, away from home. */
  readonly away: string | null;
};

export function qualitySummary(
  settings: HostSettings,
  resolve: MessageResolver = m,
): QualitySummary | null {
  if (!settings.supported) return null;
  const stream = settings.stream;
  return {
    current: qualityTitle(settings.bitrate, resolve),
    running:
      stream === null
        ? null
        : resolve(
            msg`${{ width: stream.width }}×${{ height: stream.height }} at ${{ fps: stream.fps }} fps · ${{ mbps: stream.mbps }} Mbps`,
          ),
    away: settings.away?.thisConnectionAway
      ? resolve(
          msg`Away from home: this sets the away quality (${{ quality: qualityTitle(settings.away.awayBitrate, resolve) }}).`,
        )
      : null,
  };
}

/**
 * What a resolved change means for the person, or null when it landed.
 * A refusal keeps the previous working value: the Mac's answer says which.
 */
export function qualityChangeNote(
  change: QualityChange,
  resolve: MessageResolver = m,
): string | null {
  if (change.applied) return null;
  const kept = qualityFieldValue(change.settings, change.field);
  const keptName =
    kept !== null
      ? qualityFieldName(change.field, kept, resolve)
      : change.requested !== null
        ? qualityFieldName(change.field, change.requested, resolve)
        : null;
  const asked =
    change.requested === null ? null : qualityFieldName(change.field, change.requested, resolve);
  if (keptName === null) {
    return resolve(
      asked === null
        ? msg`The Mac kept its setting; Auto is not supported.`
        : msg`The Mac kept its setting; ${{ asked }} is not supported.`,
    );
  }
  return resolve(
    asked === null
      ? msg`The Mac kept ${{ kept: keptName }}; Auto is not supported.`
      : msg`The Mac kept ${{ kept: keptName }}; ${{ asked }} is not supported.`,
  );
}
