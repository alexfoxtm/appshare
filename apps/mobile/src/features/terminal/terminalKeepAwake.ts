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

// Exact tag ownership: serialized transitions, first hold activates, last
// release deactivates. A non-holder can never clear another flag. A rejected
// release stays pending and is retried once on the next transition.
export class TerminalKeepAwake {
  private holders = 0;
  private releasePending = false;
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
    // Reconcile a release that rejected earlier: the native flag may still be
    // on. Exactly one retry per transition; a second failure stays pending.
    if (this.releasePending) {
      try {
        await this.driver.deactivate(this.tag);
        this.releasePending = false;
      } catch {
        // Still pending; the following transition gets the next retry.
      }
    }
    await this.driver.activate(this.tag);
  }

  private async release(): Promise<void> {
    try {
      await this.driver.deactivate(this.tag);
      this.releasePending = false;
    } catch (error) {
      // The holder count is already zero, so this flag is the only memory
      // that the native hold may still be live.
      this.releasePending = true;
      throw error;
    }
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
