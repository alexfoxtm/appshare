// Reads a saved `adb logcat -v threadtime` (or `-v time`) phone log.
// Only marker labels and timestamps ever leave this module; a log line's
// remaining text is never stored, returned or printed.
import {
  CONTROL_WITHDRAWAL_PREFIX,
  HEVC_TAG,
  isControlStopLabel,
  isDecoderLossLabel,
  MIRROR_TAG,
  SYNC_LOSS_PREFIX,
} from "./markers.ts";

const DAY_MS = 86_400_000;
const HALF_DAY_MS = DAY_MS / 2;
const HOUR_MS = 3_600_000;

// 12-15 21:24:31.999  1234  5678 I AppShareHevc: sync loss FEEDER_BACKLOG
const THREADTIME_LINE =
  /^(?:(\d{4})-)?(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})\.(\d{3})\s+\d+\s+\d+\s+[VDIWEF]\s+(.+?)\s*: (.*)$/;
// 12-15 21:24:31.999 I/AppShareHevc( 1234): sync loss FEEDER_BACKLOG
const TIME_LINE =
  /^(?:(\d{4})-)?(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})\.(\d{3})\s+[VDIWEF]\/([^(]+)\(\s*\d+\): (.*)$/;
const CLOCK = /^(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?$/;
const TIMESTAMP_PREFIX = /^(?:\d{4}-)?\d{2}-\d{2} \d{2}:\d{2}/;

export type MarkerKind = "sync-loss" | "control-withdrawal";

export interface LogMarker {
  readonly kind: MarkerKind;
  readonly label: string;
  readonly at: number;
}

export interface ParsedLog {
  readonly markers: readonly LogMarker[];
  readonly unknownSyncLossLabels: number;
  readonly unknownControlStopLabels: number;
  readonly timestampedLines: number;
  readonly firstAt: number | null;
  readonly lastAt: number | null;
  readonly malformedTail: boolean;
}

interface ParsedLine {
  readonly clockMs: number;
  readonly tag: string;
  readonly message: string;
}

function clockFrom(match: RegExpExecArray, hourIndex: number): number {
  const hours = Number(match[hourIndex] ?? 0);
  const minutes = Number(match[hourIndex + 1] ?? 0);
  const seconds = Number(match[hourIndex + 2] ?? 0);
  const millis = Number((match[hourIndex + 3] ?? "0").padEnd(3, "0"));
  return ((hours * 60 + minutes) * 60 + seconds) * 1000 + millis;
}

function parseLine(line: string): ParsedLine | null {
  const threadtime = THREADTIME_LINE.exec(line);
  if (threadtime !== null) {
    return {
      clockMs: clockFrom(threadtime, 4),
      tag: (threadtime[8] ?? "").trim(),
      message: threadtime[9] ?? "",
    };
  }
  const time = TIME_LINE.exec(line);
  if (time !== null) {
    return { clockMs: clockFrom(time, 4), tag: (time[8] ?? "").trim(), message: time[9] ?? "" };
  }
  return null;
}

function firstToken(rest: string): string {
  return rest.trim().split(/\s+/, 1)[0] ?? "";
}

function markerOf(tag: string, message: string): { kind: MarkerKind; label: string } | null {
  const text = message.trimStart();
  if (tag === HEVC_TAG && text.startsWith(SYNC_LOSS_PREFIX)) {
    return { kind: "sync-loss", label: firstToken(text.slice(SYNC_LOSS_PREFIX.length)) };
  }
  if (tag === MIRROR_TAG && text.startsWith(CONTROL_WITHDRAWAL_PREFIX)) {
    return {
      kind: "control-withdrawal",
      label: firstToken(text.slice(CONTROL_WITHDRAWAL_PREFIX.length)),
    };
  }
  return null;
}

export function parseLog(content: string): ParsedLog {
  const markers: LogMarker[] = [];
  const lines = content.split("\n");
  let unknownSyncLossLabels = 0;
  let unknownControlStopLabels = 0;
  let timestampedLines = 0;
  let firstAt: number | null = null;
  let lastAt: number | null = null;
  let dayOffset = 0;

  for (const line of lines) {
    const parsed = parseLine(line);
    if (parsed === null) continue;
    let at = parsed.clockMs + dayOffset;
    if (lastAt !== null && at < lastAt - HALF_DAY_MS) {
      dayOffset += DAY_MS;
      at = parsed.clockMs + dayOffset;
    }
    timestampedLines += 1;
    firstAt ??= at;
    lastAt = at;
    const marker = markerOf(parsed.tag, parsed.message);
    if (marker === null) continue;
    if (marker.kind === "sync-loss") {
      if (isDecoderLossLabel(marker.label))
        markers.push({ kind: marker.kind, label: marker.label, at });
      else unknownSyncLossLabels += 1;
    } else if (isControlStopLabel(marker.label)) {
      markers.push({ kind: marker.kind, label: marker.label, at });
    } else {
      unknownControlStopLabels += 1;
    }
  }

  const tail = lines.filter((line) => line.trim().length > 0).at(-1);
  const malformedTail =
    tail !== undefined && TIMESTAMP_PREFIX.test(tail) && parseLine(tail) === null;

  return {
    markers: markers.toSorted((left, right) => left.at - right.at),
    unknownSyncLossLabels,
    unknownControlStopLabels,
    timestampedLines,
    firstAt,
    lastAt,
    malformedTail,
  };
}

export function parseClock(value: string): number {
  const match = CLOCK.exec(value.trim());
  if (match === null) throw new Error(`Expected HH:MM:SS or HH:MM:SS.mmm, got '${value}'.`);
  const millis = Number((match[4] ?? "0").padEnd(3, "0"));
  const hours = Number(match[1] ?? 0);
  const minutes = Number(match[2] ?? 0);
  const seconds = Number(match[3] ?? 0);
  if (hours > 23 || minutes > 59 || seconds > 59)
    throw new Error(`'${value}' is not a time of day.`);
  return ((hours * 60 + minutes) * 60 + seconds) * 1000 + millis;
}

// Phase times are typed as a clock time. Put each one on the log's day (or the
// next one when the log crosses midnight) so the comparison stays absolute.
export function alignClock(clockMs: number, firstAt: number | null, lastAt: number | null): number {
  if (firstAt === null || lastAt === null) return clockMs;
  const candidates = [clockMs - DAY_MS, clockMs, clockMs + DAY_MS];
  const inside = candidates.find(
    (candidate) => candidate >= firstAt - HOUR_MS && candidate <= lastAt + HOUR_MS,
  );
  if (inside !== undefined) return inside;
  const middle = (firstAt + lastAt) / 2;
  return candidates.reduce((best, candidate) =>
    Math.abs(candidate - middle) < Math.abs(best - middle) ? candidate : best,
  );
}

const pad = (value: number, width = 2): string => String(value).padStart(width, "0");

export function formatClock(at: number): string {
  const days = Math.floor(at / DAY_MS);
  const rest = at - days * DAY_MS;
  const clock = `${pad(Math.floor(rest / HOUR_MS))}:${pad(Math.floor((rest % HOUR_MS) / 60_000))}:${pad(
    Math.floor((rest % 60_000) / 1000),
  )}.${pad(rest % 1000, 3)}`;
  if (days === 0) return clock;
  return `${clock}${days > 0 ? `+${days}d` : `${days}d`}`;
}

export function formatGap(ms: number): string {
  return `${(ms / 1000).toFixed(3)}s`;
}
