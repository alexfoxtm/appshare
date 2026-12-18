/**
 * The Mirror a process death may return to: which saved Mac was open, how it
 * was being viewed, and how long the Mac still holds the share.
 *
 * Only what a relaunch needs is written: a Mac id, an intent, the shared
 * window's own name and the hold clock. No key, address, account or traffic.
 */

import { writeFileAtomically } from "../../lib/atomic-file";
import type { ViewIntent } from "../connection/savedMacs";

/** The Mac's hold after the app leaves the foreground: the five minutes Sill used. */
export const HELD_MIRROR_HOLD_MS = 5 * 60_000;

const HELD_MIRROR_FILE = "mirror-held-session.json";
const MAX_ID = 200;
const MAX_NAME = 200;
const MAX_TITLE = 400;

export type HeldMirrorWindow = {
  readonly choiceId: string;
  readonly app: string;
  readonly title: string;
};

export type HeldMirrorSession = {
  readonly macId: string;
  readonly intent: ViewIntent;
  readonly window: HeldMirrorWindow | null;
  /** Epoch milliseconds of the pause that began the hold. */
  readonly startedAt: number;
  /** Epoch milliseconds after which the Mac's hold is over. */
  readonly deadline: number;
};

export function captureHeldMirrorSession(input: {
  readonly macId: string;
  readonly intent?: ViewIntent | undefined;
  readonly window?: HeldMirrorWindow | null;
  readonly now: number;
}): HeldMirrorSession | null {
  const macId = input.macId.trim();
  if (macId === "") return null;
  return {
    macId,
    intent: input.intent ?? "screen",
    window: input.window ?? null,
    startedAt: input.now,
    deadline: input.now + HELD_MIRROR_HOLD_MS,
  };
}

/**
 * Whether the hold can still be trusted. A clock that now reads before the
 * start (a reboot or a set-back clock) proves nothing, so it is not live.
 */
export function heldMirrorSessionLive(held: HeldMirrorSession, now: number): boolean {
  return now >= held.startedAt && now < held.deadline;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function boundedText(value: unknown, max: number): string | null {
  return typeof value === "string" && value.length > 0 && value.length <= max ? value : null;
}

function decodeWindow(value: unknown): HeldMirrorWindow | null | undefined {
  if (value === undefined || value === null) return null;
  if (!isRecord(value)) return undefined;
  const choiceId = boundedText(value.choiceId, MAX_ID);
  const app = boundedText(value.app, MAX_NAME);
  const title =
    typeof value.title === "string" && value.title.length <= MAX_TITLE ? value.title : null;
  if (choiceId === null || app === null || title === null) return undefined;
  return { choiceId, app, title };
}

export function decodeHeldMirrorSession(value: unknown): HeldMirrorSession | null {
  if (!isRecord(value)) return null;
  const macId = boundedText(value.macId, MAX_ID);
  const intent = value.intent === "window" ? "window" : value.intent === "screen" ? "screen" : null;
  const startedAt = value.startedAt;
  const deadline = value.deadline;
  const window = decodeWindow(value.window);
  if (macId === null || intent === null || window === undefined) return null;
  if (typeof startedAt !== "number" || !Number.isFinite(startedAt)) return null;
  if (typeof deadline !== "number" || !Number.isFinite(deadline) || deadline <= startedAt) {
    return null;
  }
  return { macId, intent, window, startedAt, deadline };
}

async function heldMirrorFile() {
  const { File, Paths } = await import("expo-file-system");
  return new File(Paths.document, HELD_MIRROR_FILE);
}

// Writes are ordered: a pause saves the hold and the stop that follows clears
// it, never the other way around.
let pendingWrite: Promise<void> = Promise.resolve();

function serialized(operation: () => Promise<void>): Promise<void> {
  const next = pendingWrite.then(operation, operation);
  pendingWrite = next.then(
    () => undefined,
    () => undefined,
  );
  return next;
}

export function saveHeldMirrorSession(held: HeldMirrorSession): Promise<void> {
  return serialized(async () => {
    await writeFileAtomically(await heldMirrorFile(), JSON.stringify(held));
  });
}

export function clearHeldMirrorSession(): Promise<void> {
  return serialized(async () => {
    const file = await heldMirrorFile();
    if (file.exists) file.delete();
  });
}

export async function loadHeldMirrorSession(): Promise<HeldMirrorSession | null> {
  try {
    const file = await heldMirrorFile();
    if (!file.exists) return null;
    return decodeHeldMirrorSession(JSON.parse(await file.text()));
  } catch {
    return null;
  }
}
