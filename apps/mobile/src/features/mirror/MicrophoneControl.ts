/**
 * The phone's microphone button, the only control feeding this phone's
 * microphone to the Mac. It sends `microphone.arm`/`microphone.disarm`, and
 * the Mac's answer is what makes the icon read on. The stage owns the
 * transport and placement; this module owns the state they agree on.
 */

export const MICROPHONE_ARM = "microphone.arm";
export const MICROPHONE_DISARM = "microphone.disarm";

/** Phone to Mac: one intent per tap, never a state the phone invented. */
export type MicrophoneCommand = typeof MICROPHONE_ARM | typeof MICROPHONE_DISARM;

/** Mac to phone: what became of the last command. */
export const MICROPHONE_REPLIES = [
  "microphone.armed",
  "microphone.needs-trust",
  "microphone.denied",
  "microphone.stopped",
  "microphone.replaced",
] as const;

export type MicrophoneReply = (typeof MICROPHONE_REPLIES)[number];

export function isMicrophoneReply(value: unknown): value is MicrophoneReply {
  return (MICROPHONE_REPLIES as ReadonlyArray<unknown>).includes(value);
}

/**
 * `on` only after the Mac said armed: the phone never fills the icon from its
 * own tap. `arming` and `disarming` are the one in-flight command.
 */
export type MicrophonePhase = "off" | "arming" | "on" | "disarming";

/** How long an unanswered command stays pending before the button frees itself. */
export const MICROPHONE_ANSWER_TIMEOUT_MS = 3_000;

/**
 * Why the icon is off when the person did not turn it off: the Mac asked for a
 * one-time trust, refused, stopped the input, or another phone took it. `null`
 * when off is just off.
 */
export type MicrophoneNotice = "needsTrust" | "denied" | "stopped" | "replaced" | null;

/**
 * How the in-flight command stands: `mac` once the Mac named a state for it
 * (its sheet may stay open), `expired` when the local wait ended first. The
 * command is still remembered after `expired`, so a late answer is not news.
 */
export type MicrophoneWaiting = "mac" | "expired";

export type MicrophoneState = {
  /** A mirror session with a picture is live: the button exists only then. */
  readonly inSession: boolean;
  readonly phase: MicrophonePhase;
  readonly notice: MicrophoneNotice;
  readonly waiting: MicrophoneWaiting | null;
};

export const MICROPHONE_IDLE: MicrophoneState = {
  inSession: false,
  phase: "off",
  notice: null,
  waiting: null,
};

/** A new session starts off and forgets the last one's notice. */
export function microphoneSession(state: MicrophoneState, inSession: boolean): MicrophoneState {
  if (state.inSession === inSession) return state;
  return inSession
    ? { inSession: true, phase: "off", notice: null, waiting: null }
    : MICROPHONE_IDLE;
}

/** The icon is filled/highlighted exactly while the Mac confirms the input. */
export function microphoneOn(state: MicrophoneState): boolean {
  return state.phase === "on";
}

export function microphoneBusy(state: MicrophoneState): boolean {
  return state.phase === "arming" || state.phase === "disarming";
}

/**
 * No session, or the last command unanswered: a tap is refused, not queued.
 * Once the local wait expired the button is usable again, while the command
 * stays remembered for a late answer.
 */
export function microphoneDisabled(state: MicrophoneState): boolean {
  return !state.inSession || (microphoneBusy(state) && state.waiting !== "expired");
}

/** The command one tap sends, or null while it must send nothing. */
export function microphoneCommand(state: MicrophoneState): MicrophoneCommand | null {
  if (microphoneDisabled(state)) return null;
  return state.phase === "on" || state.phase === "disarming" ? MICROPHONE_DISARM : MICROPHONE_ARM;
}

/** The tap's optimistic record: the icon stays off until the Mac answers. */
export function microphoneSent(
  state: MicrophoneState,
  command: MicrophoneCommand,
): MicrophoneState {
  if (!state.inSession) return state;
  if (command === MICROPHONE_ARM) {
    if (state.phase === "arming" && state.waiting === "expired") {
      return { ...state, waiting: null };
    }
    if (state.phase !== "off") return state;
    return { ...state, phase: "arming", notice: null, waiting: null };
  }
  if (state.phase === "disarming" && state.waiting === "expired") {
    return { ...state, waiting: null };
  }
  if (state.phase !== "on") return state;
  return { ...state, phase: "disarming", notice: null, waiting: null };
}

/**
 * One tap: the command it would send and the state that already records it.
 * A second tap reads that state, so it sends nothing until the Mac answers
 * or the timeout frees the button.
 */
export function microphonePress(state: MicrophoneState): {
  readonly state: MicrophoneState;
  readonly command: MicrophoneCommand | null;
} {
  const command = microphoneCommand(state);
  if (command === null) return { state, command: null };
  return { state: microphoneSent(state, command), command };
}

/** The Mac never answered: free the button but keep the command remembered. */
export function microphoneExpired(state: MicrophoneState): MicrophoneState {
  return microphoneBusy(state) ? { ...state, waiting: "expired" } : state;
}

/** The Mac took the command: its sheet owns the wait from here on. */
export function microphonePending(state: MicrophoneState): MicrophoneState {
  if (state.phase === "on") return { ...microphoneSent(state, MICROPHONE_DISARM), waiting: "mac" };
  if (state.phase === "off" || state.phase === "arming") {
    return { ...microphoneSent(state, MICROPHONE_ARM), waiting: "mac" };
  }
  return { ...state, waiting: "mac" };
}

/**
 * Apply one Mac answer. Arm answers belong to the arming command only, so a
 * late `armed` cannot light the button after a disarm. Stop and replaced end
 * whatever was running.
 */
export function microphoneAnswered(
  state: MicrophoneState,
  reply: MicrophoneReply,
): MicrophoneState {
  if (!state.inSession) return state;
  switch (reply) {
    case "microphone.armed":
      return state.phase === "arming"
        ? { ...state, phase: "on", notice: null, waiting: null }
        : state;
    case "microphone.needs-trust":
      return state.phase === "arming"
        ? { ...state, phase: "off", notice: "needsTrust", waiting: null }
        : state;
    case "microphone.denied":
      return state.phase === "arming"
        ? { ...state, phase: "off", notice: "denied", waiting: null }
        : state;
    case "microphone.stopped":
      return state.phase === "off"
        ? state
        : { ...state, phase: "off", notice: "stopped", waiting: null };
    case "microphone.replaced":
      return state.phase === "off"
        ? state
        : { ...state, phase: "off", notice: "replaced", waiting: null };
  }
}

/**
 * The Mac's `denied` publication. A refusal answering the person's arm is the
 * Mac's one-time trust question; a refused state that arrives on its own is the
 * phone's own denial. A held publication keeps the notice it already named.
 */
export function microphoneRefused(state: MicrophoneState): MicrophoneState {
  if (state.phase === "arming") return microphoneAnswered(state, "microphone.needs-trust");
  if (state.phase !== "off") return { ...state, phase: "off", notice: state.notice ?? "denied" };
  return state.notice === null ? { ...state, notice: "denied" } : state;
}
