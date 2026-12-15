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

// Backoff for a native transition that rejected. Bounded: after these
// attempts the flag waits for the next hold or release to drive it.
const RETRY_DELAYS_MS = [0, 250, 1000] as const;

// Exact tag ownership: serialized transitions, first hold activates, last
// release deactivates. A non-holder can never clear another flag. A rejected
// activation or release stays pending and reconciles on the next transition
// or retry timer.
export class TerminalKeepAwake {
  private holders = 0;
  private acquirePending = false;
  private releasePending = false;
  private acquireRetryAttempt = 0;
  private releaseRetryAttempt = 0;
  private acquireRetryTimer: ReturnType<typeof setTimeout> | null = null;
  private releaseRetryTimer: ReturnType<typeof setTimeout> | null = null;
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
    this.cancelAcquireRetry();
    this.acquireRetryAttempt = 0;
    if (this.releasePending) await this.retryRelease();
    try {
      await this.driver.activate(this.tag);
      this.settleAcquire();
    } catch (error) {
      // Holders remain, so this flag is the only memory that screen-on is
      // still wanted; retry until the bound or a successful activation.
      this.acquirePending = true;
      this.scheduleAcquireRetry();
      throw error;
    }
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

  // One attempt per trigger: a failure re-arms the next bounded timer, so an
  // active Terminal reconciles after a rejected activation without a new hold.
  private async retryAcquire(): Promise<void> {
    if (!this.acquirePending || this.holders === 0) return;
    try {
      await this.driver.activate(this.tag);
      this.settleAcquire();
    } catch {
      this.scheduleAcquireRetry();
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

  private scheduleAcquireRetry(): void {
    if (this.acquireRetryTimer !== null || this.acquireRetryAttempt >= RETRY_DELAYS_MS.length) {
      return;
    }
    const delay = RETRY_DELAYS_MS[this.acquireRetryAttempt] ?? 0;
    this.acquireRetryAttempt += 1;
    this.acquireRetryTimer = setTimeout(() => {
      this.acquireRetryTimer = null;
      if (this.holders === 0) return; // the release owns the flag again
      this.enqueue(() => this.retryAcquire());
    }, delay);
  }

  private scheduleReleaseRetry(): void {
    if (this.releaseRetryTimer !== null || this.releaseRetryAttempt >= RETRY_DELAYS_MS.length) {
      return;
    }
    const delay = RETRY_DELAYS_MS[this.releaseRetryAttempt] ?? 0;
    this.releaseRetryAttempt += 1;
    this.releaseRetryTimer = setTimeout(() => {
      this.releaseRetryTimer = null;
      if (this.holders > 0) return; // the next release owns the flag again
      this.enqueue(() => this.retryRelease());
    }, delay);
  }

  private settleAcquire(): void {
    this.acquirePending = false;
    this.acquireRetryAttempt = 0;
    this.cancelAcquireRetry();
  }

  private settleRelease(): void {
    this.releasePending = false;
    this.releaseRetryAttempt = 0;
    this.cancelReleaseRetry();
  }

  private cancelAcquireRetry(): void {
    if (this.acquireRetryTimer === null) return;
    clearTimeout(this.acquireRetryTimer);
    this.acquireRetryTimer = null;
  }

  private cancelReleaseRetry(): void {
    if (this.releaseRetryTimer === null) return;
    clearTimeout(this.releaseRetryTimer);
    this.releaseRetryTimer = null;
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
