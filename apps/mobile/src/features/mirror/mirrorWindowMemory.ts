/**
 * The last window shared on one Mac, kept for the return from a background:
 * the stage mounts again and attaches it instead of opening a silent chooser.
 * A process restart loses it, as it loses the held session itself.
 */

import type { WindowChoice } from "../../../modules/appshare-mirror/src/index.ts";

export type RememberedWindow = {
  readonly macId: string;
  /** The Mac's opaque choice id for that offer, when the window is still the same one. */
  readonly choiceId: string;
  readonly app: string;
  readonly title: string;
};

const remembered = new Map<string, RememberedWindow>();

function clean(value: string): string {
  return value.trim();
}

/** Keep one window per Mac: a later share replaces the earlier one. */
export function rememberWindow(
  macId: string,
  choice: Pick<WindowChoice, "id" | "app" | "title">,
): RememberedWindow | null {
  const app = clean(choice.app);
  const title = clean(choice.title);
  if (macId.trim() === "" || choice.id.trim() === "" || app === "") return null;
  const next: RememberedWindow = { macId, choiceId: choice.id, app, title };
  remembered.set(macId, next);
  return next;
}

export function recallWindow(macId: string): RememberedWindow | null {
  return remembered.get(macId) ?? null;
}

export function forgetWindow(macId: string): void {
  remembered.delete(macId);
}

/** What the fresh offer says about the remembered window. */
export type WindowResumeMatch =
  | { readonly kind: "found"; readonly choice: WindowChoice }
  | { readonly kind: "missing" }
  | { readonly kind: "ambiguous" };

/**
 * Resolve the remembered window in a fresh offer by app and title: a choice
 * id is valid only inside its own offer, so it is kept but never the identity.
 * One matching row is the same window; two are ambiguous, never guessed.
 */
export function matchWindow(
  rememberedWindow: RememberedWindow,
  choices: readonly WindowChoice[],
): WindowResumeMatch {
  const windows = choices.filter((choice) => choice.kind === "window");
  const sameName = windows.filter(
    (choice) =>
      clean(choice.app) === rememberedWindow.app &&
      clean(choice.title || choice.app) === (rememberedWindow.title || rememberedWindow.app),
  );
  if (sameName.length === 1) return { kind: "found", choice: sameName[0]! };
  return { kind: sameName.length === 0 ? "missing" : "ambiguous" };
}
