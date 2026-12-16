/**
 * Holds the phone awake while a Mirror is live and in front, with a ten-minute
 * idle limit. The Terminal's exact-tag hold runs under the Mirror's own tag,
 * plus one re-armed timer: a touch, key press or control use extends the
 * budget without a render, and letting go stays the only way to leave a hold.
 */

import { useCallback, useEffect, useState } from "react";

import { TerminalKeepAwake } from "../terminal/terminalKeepAwake";

/**
 * The Mirror's own keep-awake tag. Expo holds one lock per tag, so the
 * Terminal's release can never clear a live Mirror, or the reverse.
 */
export const MIRROR_KEEP_AWAKE_TAG = "appshare-mirror";

/** No touch, key press or control use on the Mirror for this long may sleep. */
export const MIRROR_KEEP_AWAKE_IDLE_MS = 10 * 60_000;

export interface KeepAwakeHolder {
  hold(): () => void;
}

// The Terminal's holder is the app's one exact-tag screen-on controller
// (serialized transitions, bounded retries); the Mirror runs its own instance
// on its own tag with the shared expo driver.
export const mirrorKeepAwake = new TerminalKeepAwake(undefined, MIRROR_KEEP_AWAKE_TAG);

/**
 * The awake budget for one Mirror: held while live, re-armed by activity,
 * dropped when the idle limit passes, when the Mirror stops being live or in
 * front, or on unmount. The hold and the timer live in fields, so a touch
 * never renders anything.
 */
export class MirrorAwakeCycle {
  private live = false;
  private release: (() => void) | null = null;
  private timer: ReturnType<typeof setTimeout> | null = null;

  constructor(
    private readonly holder: KeepAwakeHolder = mirrorKeepAwake,
    private readonly idleMs: number = MIRROR_KEEP_AWAKE_IDLE_MS,
  ) {}

  /** Starts the budget when the Mirror becomes live and in front; ends it otherwise. */
  setLive(live: boolean): void {
    if (live === this.live) return;
    this.live = live;
    if (!live) {
      this.stop();
      return;
    }
    this.hold();
    this.arm();
  }

  /** A touch, key press or control use: re-holds after an idle drop, re-arms the timer. */
  noteActivity(): void {
    if (!this.live) return;
    this.hold();
    this.arm();
  }

  private hold(): void {
    if (this.release !== null) return;
    this.release = this.holder.hold();
  }

  private arm(): void {
    if (this.timer !== null) clearTimeout(this.timer);
    this.timer = setTimeout(() => {
      this.timer = null;
      this.release?.();
      this.release = null;
    }, this.idleMs);
  }

  private stop(): void {
    if (this.timer !== null) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    this.release?.();
    this.release = null;
  }
}

/**
 * Holds the screen on while `live` and returns the activity notifier for the
 * stage's touch surface. The effect cleanup is the only release path for the
 * hold; the holder's queue still drops a late native activation.
 */
export function useMirrorKeepAwake(live: boolean): () => void {
  // One cycle per mount; state, not a ref, so render never reads a ref.
  const [cycle] = useState(() => new MirrorAwakeCycle());
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- holds the native screen-on flag exactly while the Mirror is live and in front
  useEffect(() => {
    cycle.setLive(live);
    return () => cycle.setLive(false);
  }, [cycle, live]);
  return useCallback(() => cycle.noteActivity(), [cycle]);
}
