/**
 * The one honest input label for a shared picture: "Control" only while the
 * Mac's grant is active on this presentation, "View only" otherwise.
 *
 * It restates facts the session already holds - the host's `canControl`, its
 * consent phase and the stage's readiness - and never asks for anything, so
 * drawing it cannot request, grant or revive control. The wire exposes one
 * host boolean, so a false `canControl` cannot say whether Accessibility is
 * missing or the Mac's user declined; both read as `hostNotAllowing` instead
 * of a guessed cause.
 */

/** The stage's control readiness (`MirrorControlPhase`), restated without a runtime import. */
export type MirrorControlReadiness =
  | "unavailable"
  | "available"
  | "requesting"
  | "pending"
  | "active"
  | "stopping";

export type MirrorControlReason =
  | "windowShare"
  | "waitingForMac"
  | "askingMac"
  | "stopping"
  | "hostNotAllowing";

export type MirrorControlLabel = {
  readonly mode: "control" | "viewOnly";
  /** A short, known cause for a view-only picture; null when nothing is known. */
  readonly reason: MirrorControlReason | null;
};

export type MirrorControlLabelInput = {
  /** The picture on screen; `none` draws no label at all. */
  readonly picture: "none" | "screen" | "window";
  /** The host's capability bit for the shown display, when it publishes one. */
  readonly canControl: boolean | undefined;
  /** The Mac's consent for this presentation, when it publishes one. */
  readonly consent: "available" | "pending" | "active" | undefined;
  /** The stage's readiness for this exact presentation. */
  readonly readiness: MirrorControlReadiness;
};

export function mirrorControlLabel(input: MirrorControlLabelInput): MirrorControlLabel | null {
  if (input.picture === "none") return null;
  // Readiness is the whole answer: an active consent on a stale presentation
  // is not input, and only this exact presentation can say it is.
  if (input.readiness === "active") return { mode: "control", reason: null };
  return { mode: "viewOnly", reason: viewOnlyReason(input) };
}

function viewOnlyReason(input: MirrorControlLabelInput): MirrorControlReason | null {
  if (input.readiness === "stopping") return "stopping";
  if (input.readiness === "requesting") return "askingMac";
  if (input.readiness === "pending" || input.consent === "pending") return "waitingForMac";
  if (input.picture === "window") return "windowShare";
  if (input.canControl === false) return "hostNotAllowing";
  return null;
}
