/**
 * The one pre-background warning for a live Mirror share.
 *
 * Verified on this build before writing the copy:
 * - iOS: a real background ends the Mirror session: the route retires it on
 *   the `background` app state (`mirrorPresence.ts`), matching the native
 *   `OnAppEntersBackground`;
 * - Android: `background` is a pause (split screen, pop-up, the shade) and
 *   keeps the session; the Activity stop is the real leave, reported by the
 *   native `onActivityStopped` listener in the route;
 * - `inactive` alone is a foreground interruption (panel, Control Centre,
 *   app-switcher preview): the session stays mounted, so the note warns
 *   about continuing to the background instead of claiming sharing already
 *   stopped;
 * - the opened Terminal has its own suspension rules and is not this share,
 *   so the copy names sharing, not the app's whole work.
 */

import { msg } from "gt-react-native";

import { m } from "../../i18n/messages";

export type MirrorBackgroundFacts = {
  /** The app state React Native reports; null/unknown before the first event. */
  readonly appState: string | null | undefined;
  /** A live share is mounted (starting, sharing or switching). */
  readonly sharing: boolean;
};

/** The warning to draw while the app is about to leave, or null. */
export function mirrorBackgroundNote(facts: MirrorBackgroundFacts): string | null {
  if (!facts.sharing) return null;
  // Only the pre-background state: `background` needs no warning (iOS retires
  // the share there, Android keeps the pause) and `active` is still here.
  if (facts.appState !== "inactive") return null;
  return m(msg("Sharing stops when AppShare goes to the background."));
}
