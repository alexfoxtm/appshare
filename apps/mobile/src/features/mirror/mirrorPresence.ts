/**
 * What one app-state change means for a live Mirror route.
 * iOS: `inactive` keeps the session, `background` leaves.
 * Android reports `background` on a mere pause (split screen, pop-up, the
 * shade), so it keeps the route until the native `onActivityStopped`.
 */
export type MirrorPresence = {
  /** The person can see and operate the mirror right now. */
  readonly interactive: boolean;
  /** The authorized session may stay mounted. */
  readonly foreground: boolean;
};

/**
 * How long an iOS background may last before it is a leave. A posture change
 * can hand the scene over and report `background` for a moment; the Mirror
 * must survive that as a re-layout, never a reconnect. A real background
 * stays away, so time is what settles it.
 */
export const MIRROR_BACKGROUND_GRACE_MS = 1_500;

/** Whether a background that began at `since` has outlived the grace. */
export function mirrorBackgroundSettled(since: number | null, now: number): boolean {
  return since !== null && now - since >= MIRROR_BACKGROUND_GRACE_MS;
}

export function mirrorPresence(
  appState: string | null | undefined,
  focused: boolean,
  platform: string,
  /**
   * A background is in progress but may still be a posture handoff. It is an
   * interruption like `inactive`: no controls, but the session stays mounted.
   */
  backgroundPending = false,
): MirrorPresence {
  const leaving = retiresMirrorOnAppState(appState, platform);
  if (leaving && backgroundPending) {
    return { interactive: false, foreground: focused };
  }
  // Android's `background` is a pause while the window stays visible; the
  // unfocused window cannot receive touches, so keeping the UI live is safe
  // and is what keeps the sheet, the dialogs and the picture on screen.
  const paused = !leaving && appState === "background";
  return {
    interactive: focused && !leaving && (appState === "active" || paused),
    // `unknown` is the brief Android start-up value; only a real leave ends
    // the session. `extension` is not a Mirror host state at all.
    foreground: focused && !leaving,
  };
}

/**
 * Why a Mirror route stopped being in front. Only a navigation blur ends the
 * press; a background or an Android Activity stop keeps it for the return.
 */
export type MirrorRouteInactive = "blur" | "background" | "stopped";

/** Whether this app-state change still ends the route (the deliberate path). */
export function retiresMirrorOnAppState(
  appState: string | null | undefined,
  platform: string,
): boolean {
  if (appState === "extension") return true;
  // Android's stop is reported by the native module, not by AppState.
  if (platform === "android") return false;
  return appState === "background";
}
