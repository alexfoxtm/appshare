import { activateKeepAwakeAsync, deactivateKeepAwake } from "expo-keep-awake";
import { useEffect } from "react";

/**
 * The one keep-awake tag this app owns. It is never Expo's default tag, so a
 * release can only ever drop this app's lock, never another module's.
 */
export const TERMINAL_KEEP_AWAKE_TAG = "appshare-home-terminal";

export interface KeepAwakeDriver {
  readonly activate: (tag: string) => Promise<void>;
  readonly deactivate: (tag: string) => Promise<void>;
}

const expoDriver: KeepAwakeDriver = {
  activate: (tag) => activateKeepAwakeAsync(tag),
  deactivate: (tag) => deactivateKeepAwake(tag),
};

// Backoff for a release that rejected with no holder left to drive another
// transition. Bounded: after these attempts the flag waits for the next hold.
const RELEASE_RETRY_DELAYS_MS = [0, 250, 1000] as const;

// Exact tag ownership: serialized transitions, first hold activates, last
// release deactivates. A non-holder can never clear another flag. A rejected
// release stays pending and reconciles on the next transition or retry timer.
export class TerminalKeepAwake {
  private holders = 0;
  private releasePending = false;
  private retryAttempt = 0;
  private retryTimer: ReturnType<typeof setTimeout> | null = null;
  private transition: Promise<void> = Promise.resolve();

  constructor(
    private readonly driver: KeepAwakeDriver = expoDriver,
    private readonly tag: string = TERMINAL_KEEP_AWAKE_TAG,
  ) {}

  /** Takes one hold. The returned release is exact and idempotent. */
  hold(): () => void {
    this.holders += 1;
    if (this.holders === 1) this.enqueue(() => this.acquire());
    let released = false;
    return () => {
      if (released) return;
      released = true;
      this.holders -= 1;
      if (this.holders === 0) this.enqueue(() => this.release());
    };
  }

  private async acquire(): Promise<void> {
    this.cancelReleaseRetry();
    if (this.releasePending) await this.retryRelease();
    await this.driver.activate(this.tag);
  }

  private async release(): Promise<void> {
    try {
      await this.driver.deactivate(this.tag);
      this.settleRelease();
    } catch (error) {
      // The holder count is already zero, so this flag is the only memory
      // that the native hold may still be live.
      this.releasePending = true;
      this.scheduleReleaseRetry();
      throw error;
    }
  }

  // One attempt per trigger: a failure re-arms the next bounded timer, so a
  // final release still reconciles after unmount without any new transition.
  private async retryRelease(): Promise<void> {
    if (!this.releasePending) return;
    try {
      await this.driver.deactivate(this.tag);
      this.settleRelease();
    } catch {
      this.scheduleReleaseRetry();
    }
  }

  private scheduleReleaseRetry(): void {
    if (this.retryTimer !== null || this.retryAttempt >= RELEASE_RETRY_DELAYS_MS.length) return;
    const delay = RELEASE_RETRY_DELAYS_MS[this.retryAttempt] ?? 0;
    this.retryAttempt += 1;
    this.retryTimer = setTimeout(() => {
      this.retryTimer = null;
      if (this.holders > 0) return; // the next release owns the flag again
      this.enqueue(() => this.retryRelease());
    }, delay);
  }

  private settleRelease(): void {
    this.releasePending = false;
    this.retryAttempt = 0;
    this.cancelReleaseRetry();
  }

  private cancelReleaseRetry(): void {
    if (this.retryTimer === null) return;
    clearTimeout(this.retryTimer);
    this.retryTimer = null;
  }

  private enqueue(step: () => Promise<void>): void {
    this.transition = this.transition.then(step, step).catch(() => {});
  }
}

export const terminalKeepAwake = new TerminalKeepAwake();

/**
 * Holds the screen on while `active` and releases on every other transition.
 * Close, blur, lock, unmount and a failed session all clear `active`; the
 * effect cleanup is the only release.
 */
export function useTerminalKeepAwake(active: boolean): void {
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- holds the native screen-on flag exactly while this component is mounted and active
  useEffect(() => {
    if (!active) return;
    return terminalKeepAwake.hold();
  }, [active]);
}
