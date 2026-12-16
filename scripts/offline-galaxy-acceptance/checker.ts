import { alignClock, formatClock, formatGap, type ParsedLog } from "./log.ts";
import { DECODER_LOSS, FEEDER_BACKLOG, USER_ACTION } from "./markers.ts";

export type Verdict = "fixed" | "still-broken" | "not-tested";
export type PhaseKind = "stop" | "overload";

export interface Phase {
  readonly kind: PhaseKind;
  readonly start: number;
  readonly end: number;
}

export interface PhaseFinding {
  readonly phase: Phase;
  readonly evidencedAt: number | null;
}

export interface DecoderStop {
  readonly at: number;
  readonly backlogAt: number | null;
  readonly gapMs: number | null;
}

export interface CheckReport {
  readonly verdict: Verdict;
  readonly reasons: readonly string[];
  readonly phases: readonly PhaseFinding[];
  readonly backlogLosses: readonly number[];
  readonly controlWithdrawals: readonly { readonly label: string; readonly at: number }[];
  readonly decoderStops: readonly DecoderStop[];
  readonly windowMs: number;
  readonly unknownSyncLossLabels: number;
  readonly unknownControlStopLabels: number;
  readonly lastAt: number | null;
}

export const DEFAULT_WINDOW_MS = 5_000;

function align(phase: Phase, log: ParsedLog): Phase {
  return {
    kind: phase.kind,
    start: alignClock(phase.start, log.firstAt, log.lastAt),
    end: alignClock(phase.end, log.firstAt, log.lastAt),
  };
}

export function checkLog(
  log: ParsedLog,
  phases: readonly Phase[],
  windowMs = DEFAULT_WINDOW_MS,
): CheckReport {
  const aligned = phases.map((phase) => align(phase, log));
  const expectedAt = (at: number): boolean =>
    aligned.some((phase) => at >= phase.start && at <= phase.end);

  const backlogLosses = log.markers
    .filter((marker) => marker.kind === "sync-loss" && marker.label === FEEDER_BACKLOG)
    .map((marker) => marker.at)
    .toSorted((left, right) => left - right);
  const controlWithdrawals = log.markers
    .filter((marker) => marker.kind === "control-withdrawal")
    .map((marker) => ({ label: marker.label, at: marker.at }));
  const decoderStops = controlWithdrawals
    .filter((withdrawal) => withdrawal.label === DECODER_LOSS && !expectedAt(withdrawal.at))
    .map((withdrawal) => {
      const backlogAt =
        backlogLosses
          .toReversed()
          .find((loss) => loss <= withdrawal.at && withdrawal.at - loss <= windowMs) ?? null;
      return {
        at: withdrawal.at,
        backlogAt,
        gapMs: backlogAt === null ? null : withdrawal.at - backlogAt,
      };
    });

  const phaseFindings = aligned.map((phase) => {
    const wanted =
      phase.kind === "stop"
        ? { kind: "control-withdrawal" as const, label: USER_ACTION }
        : { kind: "sync-loss" as const, label: FEEDER_BACKLOG };
    const hit = log.markers.find(
      (marker) =>
        marker.kind === wanted.kind &&
        marker.label === wanted.label &&
        marker.at >= phase.start &&
        marker.at <= phase.end,
    );
    return { phase, evidencedAt: hit?.at ?? null };
  });

  const reasons: string[] = [];
  if (log.timestampedLines === 0) reasons.push("empty-log");
  else if (log.markers.length === 0) reasons.push("no-marker-lines");
  if (log.malformedTail) reasons.push("malformed-last-line");
  const lastPhaseEnd = aligned.length === 0 ? null : Math.max(...aligned.map((phase) => phase.end));
  if (lastPhaseEnd !== null && log.lastAt !== null && log.lastAt < lastPhaseEnd) {
    reasons.push("log-ends-before-a-marked-phase");
  }
  if (aligned.length === 0) reasons.push("no-expected-phases-given");
  if (phaseFindings.some((finding) => finding.evidencedAt === null))
    reasons.push("marked-phase-not-evidenced");
  if (controlWithdrawals.length === 0 && decoderStops.length === 0)
    reasons.push("no-control-marker");
  if (log.unknownSyncLossLabels + log.unknownControlStopLabels > 0)
    reasons.push("unrecognized-marker-label");

  const verdict: Verdict =
    decoderStops.length > 0 ? "still-broken" : reasons.length > 0 ? "not-tested" : "fixed";

  return {
    verdict,
    reasons,
    phases: phaseFindings,
    backlogLosses,
    controlWithdrawals,
    decoderStops,
    windowMs,
    unknownSyncLossLabels: log.unknownSyncLossLabels,
    unknownControlStopLabels: log.unknownControlStopLabels,
    lastAt: log.lastAt,
  };
}

const VERDICT_TEXT: Readonly<Record<Verdict, string>> = {
  fixed: "FIXED FOR THIS RUN",
  "still-broken": "STILL BROKEN",
  "not-tested": "NOT TESTED",
};

// Everything printed here is a formatted time, a known label, a count or a
// fixed reason word. Raw log text never reaches the output.
export function renderReport(report: CheckReport): string {
  const lines: string[] = [`galaxy-checker: ${VERDICT_TEXT[report.verdict]}`];
  for (const stop of report.decoderStops) {
    if (stop.backlogAt !== null) {
      lines.push(
        `  control stopped: sync loss FEEDER_BACKLOG at ${formatClock(stop.backlogAt)} -> control withdrawal DECODER_LOSS at ${formatClock(stop.at)} (gap ${formatGap(stop.gapMs ?? 0)})`,
      );
    } else {
      lines.push(
        `  control stopped: control withdrawal DECODER_LOSS at ${formatClock(stop.at)} (no FEEDER_BACKLOG within ${formatGap(report.windowMs)})`,
      );
    }
  }
  // Any other stop outside a phase is not this P0, but the tester must see it.
  for (const stop of report.controlWithdrawals) {
    const inPhase = report.phases.some(
      ({ phase }) => stop.at >= phase.start && stop.at <= phase.end,
    );
    if (stop.label !== DECODER_LOSS && !inPhase) {
      lines.push(
        `  other control stop outside a marked phase: ${stop.label} at ${formatClock(stop.at)}`,
      );
    }
  }
  for (const finding of report.phases) {
    const range = `${formatClock(finding.phase.start)}-${formatClock(finding.phase.end)}`;
    const marker =
      finding.phase.kind === "stop" ? "control withdrawal USER_ACTION" : "sync loss FEEDER_BACKLOG";
    const evidence =
      finding.evidencedAt === null
        ? `not evidenced (${marker})`
        : `${marker} at ${formatClock(finding.evidencedAt)}`;
    lines.push(`  ${finding.phase.kind} phase ${range}: ${evidence}`);
  }
  if (report.verdict === "not-tested" && report.reasons.length > 0) {
    lines.push(`  reasons: ${report.reasons.join(", ")}`);
  }
  lines.push(
    `summary: ${report.backlogLosses.length} backlog loss(es), ${report.controlWithdrawals.length} control withdrawal(s), ${report.decoderStops.length} unexpected decoder stop(s), window ${formatGap(report.windowMs)}`,
  );
  return lines.join("\n");
}
