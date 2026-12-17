import type { TerminalSessionState } from "@t3tools/client-runtime/state/terminal";

export type TerminalErrorView =
  | { readonly kind: "none" }
  | { readonly kind: "replace"; readonly reason: string }
  | { readonly kind: "notice"; readonly reason: string };

/**
 * A failed terminal command has a reason, but a session already on screen is
 * not cleared to show it: the terminal stays mounted and the reason is a
 * notice over it. Only a failure with nothing to keep replaces the screen.
 */
export function resolveTerminalErrorView(input: {
  readonly error: string | null;
  readonly canOperate: boolean;
  readonly status: TerminalSessionState["status"];
  readonly hasSession: boolean;
}): TerminalErrorView {
  if (input.error === null) return { kind: "none" };
  if (input.canOperate && input.status !== "error") return { kind: "none" };
  return input.hasSession
    ? { kind: "notice", reason: input.error }
    : { kind: "replace", reason: input.error };
}
