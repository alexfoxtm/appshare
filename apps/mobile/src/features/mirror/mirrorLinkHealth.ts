/**
 * The Mirror link's compact health note from measured facts only: the running
 * stream, the Home path sample, and the live connection/share phases. An
 * unmeasured fact stays null; Behind/Stalled appear only when a measured value
 * proves them, and thresholds are display policy, never measurements.
 */

import { msg } from "gt-react-native";

import { m } from "../../i18n/messages";
import type {
  ConnectionState,
  HostSettings,
  ShareState,
} from "../../../modules/appshare-mirror/src/index.ts";
import { mirrorDurationText } from "./durationText";

export type MirrorLinkHealthState = "healthy" | "degraded" | "poor" | "unknown";

export type MirrorLinkFacts = {
  /** The connection the session holds; a live note needs a connected link. */
  readonly connection: ConnectionState | null;
  /** The share the session holds; a live note needs a sharing picture. */
  readonly share: ShareState | null;
  /** The Mac's host settings (quality); null before it sends one. */
  readonly settings: HostSettings | null;
  /** Measured round trip to the Mac in ms; null or absent when unmeasured. */
  readonly rttMs?: number | null;
  /** Age of that sample in ms; an old sample is shown as old, never ranked as current. */
  readonly sampleAgeMs?: number | null;
  /** Measured frame delay behind the Mac's picture in ms; null or absent when unmeasured. */
  readonly behindMs?: number | null;
  /** Measured time without a new frame while the Mac's screen moved, in ms. */
  readonly stalledMs?: number | null;
};

export type MirrorLinkHealth = {
  readonly state: MirrorLinkHealthState;
  /** The health word alone, e.g. "Link good". */
  readonly word: string;
  /** The measured numbers and words in a fixed order; empty when nothing was measured. */
  readonly measured: readonly string[];
  /** A measured frame delay rates degraded or worse. */
  readonly behind: boolean;
  /** A measured no-frame stretch rates degraded or worse. */
  readonly stalled: boolean;
  /** The compact line: the health word plus the measured facts. */
  readonly title: string;
};

/** A sample older than this is displayed, but never ranked as the current link. */
export const MIRROR_LINK_SAMPLE_FRESH_MS = 60_000;

const RTT_DEGRADED_MS = 100;
const RTT_POOR_MS = 250;
const BEHIND_DEGRADED_MS = 250;
const BEHIND_POOR_MS = 1_000;
const STALLED_DEGRADED_MS = 1_000;
const STALLED_POOR_MS = 2_000;
const FPS_DEGRADED = 30;
const FPS_POOR = 15;

/** A measured non-negative finite number, or null: anything else is no fact. */
function measuredNumber(value: number | null | undefined): number | null {
  return value != null && Number.isFinite(value) && value >= 0 ? value : null;
}

/** A live picture on a connected link is the only state the note describes. */
function liveShare(facts: MirrorLinkFacts): boolean {
  return facts.connection?.phase === "connected" && facts.share?.phase === "sharing";
}

/**
 * The running stream's own rate. Below 30 fps the picture visibly steps and
 * below 15 it barely moves; above that it is fine whatever the Mac's limit is
 * (a limit is a cap, not what the display can do).
 */
function fpsState(fps: number): MirrorLinkHealthState {
  if (fps < FPS_POOR) return "poor";
  if (fps < FPS_DEGRADED) return "degraded";
  return "healthy";
}

const WORST: Readonly<Record<MirrorLinkHealthState, number>> = {
  unknown: -1,
  healthy: 0,
  degraded: 1,
  poor: 2,
};

function worst(states: readonly MirrorLinkHealthState[]): MirrorLinkHealthState {
  return states.reduce<MirrorLinkHealthState>(
    (acc, state) => (WORST[state] > WORST[acc] ? state : acc),
    "unknown",
  );
}

/**
 * One note for a live picture, or null when there is nothing to describe (no
 * connected link, or no sharing picture). The caller renders nothing for null.
 */
export function mirrorLinkHealth(facts: MirrorLinkFacts): MirrorLinkHealth | null {
  if (!liveShare(facts)) return null;
  const settings = facts.settings?.supported === true ? facts.settings : null;
  const fps = measuredNumber(settings?.stream?.fps);
  const targetFps = measuredNumber(settings?.maxFPS);
  const rtt = measuredNumber(facts.rttMs);
  const sampleAge = measuredNumber(facts.sampleAgeMs);
  const rttFresh = rtt !== null && (sampleAge === null || sampleAge <= MIRROR_LINK_SAMPLE_FRESH_MS);
  const behindMs = measuredNumber(facts.behindMs);
  const stalledMs = measuredNumber(facts.stalledMs);

  const states: MirrorLinkHealthState[] = [];
  if (stalledMs !== null) {
    states.push(
      stalledMs >= STALLED_POOR_MS
        ? "poor"
        : stalledMs >= STALLED_DEGRADED_MS
          ? "degraded"
          : "healthy",
    );
  }
  if (behindMs !== null) {
    states.push(
      behindMs >= BEHIND_POOR_MS ? "poor" : behindMs >= BEHIND_DEGRADED_MS ? "degraded" : "healthy",
    );
  }
  if (rttFresh) {
    states.push(rtt >= RTT_POOR_MS ? "poor" : rtt >= RTT_DEGRADED_MS ? "degraded" : "healthy");
  }
  if (fps !== null) states.push(fpsState(fps));

  const state = worst(states);
  const stalled = stalledMs !== null && stalledMs >= STALLED_DEGRADED_MS;
  const behind = behindMs !== null && behindMs >= BEHIND_DEGRADED_MS;

  const measured: string[] = [];
  if (stalledMs !== null && stalledMs >= STALLED_DEGRADED_MS) {
    measured.push(`no frame for ${mirrorDurationText(stalledMs)}`);
  }
  if (behindMs !== null) measured.push(`frame delay ${mirrorDurationText(behindMs)}`);
  if (fps !== null) {
    measured.push(
      targetFps !== null && fps < targetFps ? `${fps} of ${targetFps} fps` : `${fps} fps`,
    );
  }
  if (rtt !== null) {
    measured.push(
      rttFresh
        ? `RTT ${Math.round(rtt)} ms`
        : `RTT ${Math.round(rtt)} ms (${mirrorDurationText(sampleAge ?? 0)} old)`,
    );
  }

  const word =
    state === "unknown"
      ? m(msg("Link quality unknown"))
      : stalled
        ? m(msg("Link stalled"))
        : behind
          ? m(msg("Link behind"))
          : state === "healthy"
            ? m(msg("Link good"))
            : state === "degraded"
              ? m(msg("Link slow"))
              : m(msg("Link poor"));

  return {
    state,
    word,
    measured,
    behind,
    stalled,
    title: measured.length === 0 ? word : `${word} · ${measured.join(" · ")}`,
  };
}
