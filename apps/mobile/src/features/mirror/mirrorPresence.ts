/**
 * What one app-state change means for a live Mirror route: `inactive` is a
 * foreground interruption (panel, Control Centre, switcher preview), so the
 * session stays but nothing may act; `background` is a real leave and still
 * ends it, exactly as the native admission deliberately does.
 */
export type MirrorPresence = {
  /** The person can see and operate the mirror right now. */
  readonly interactive: boolean;
  /** The authorized session may stay mounted. */
  readonly foreground: boolean;
};

export function mirrorPresence(
  appState: string | null | undefined,
  focused: boolean,
): MirrorPresence {
  return {
    interactive: focused && appState === "active",
    // `unknown` is the brief Android start-up value; only a real background
    // ends the session. `extension` is not a Mirror host state at all.
    foreground: focused && appState !== "background" && appState !== "extension",
  };
}

/** Whether this app-state change still ends the route (the deliberate path). */
export function retiresMirrorOnAppState(appState: string | null | undefined): boolean {
  return appState === "background" || appState === "extension";
}
