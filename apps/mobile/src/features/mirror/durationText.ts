/**
 * Carry-safe duration labels for measured spans. The Mirror link note and the
 * AppShare Network sample age share this rounding so a value that rounds up
 * into the next unit reads in that unit, never "1000 ms", "60 s", "60.0 s" or
 * "60 min".
 */

type DurationPrecision = {
  /** Values that round below this many ms read in milliseconds. */
  readonly millisecondLimit: number;
  /** Round seconds to tenths (the Mirror note) or whole seconds (sample age). */
  readonly tenthsOfSecond: boolean;
};

const MIRROR_DURATION: DurationPrecision = { millisecondLimit: 1_000, tenthsOfSecond: true };
const SAMPLE_AGE_DURATION: DurationPrecision = { millisecondLimit: 10_000, tenthsOfSecond: false };

function durationLabel(ms: number, precision: DurationPrecision): string {
  const roundedMs = Math.round(ms);
  if (roundedMs < precision.millisecondLimit) return `${roundedMs} ms`;
  if (precision.tenthsOfSecond) {
    const tenths = Math.round(ms / 100);
    if (tenths < 600) {
      return tenths % 10 === 0 ? `${tenths / 10} s` : `${(tenths / 10).toFixed(1)} s`;
    }
  } else {
    const seconds = Math.round(ms / 1_000);
    if (seconds < 60) return `${seconds} s`;
  }
  const minutes = Math.round(ms / 60_000);
  if (minutes < 60) return `${minutes} min`;
  return `${Math.round(ms / 3_600_000)} h`;
}

/** "300 ms", "2.5 s", "2 min", "1 h": a measured span, never a predicted one. */
export function mirrorDurationText(ms: number): string {
  return durationLabel(ms, MIRROR_DURATION);
}

/** Compact duration for a native-reported age; never a predicted value. */
export function sampleAgeDurationText(ageMs: number): string {
  return durationLabel(ageMs, SAMPLE_AGE_DURATION);
}
