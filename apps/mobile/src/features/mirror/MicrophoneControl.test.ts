/**
 * The microphone reducer: one command per tap, and an unanswered command
 * frees the button after its timeout instead of pinning it forever.
 */

import { expect, it } from "vite-plus/test";

import {
  MICROPHONE_ARM,
  MICROPHONE_DISARM,
  MICROPHONE_IDLE,
  microphoneAnswered,
  microphoneCommand,
  microphoneDisabled,
  microphoneExpired,
  microphonePending,
  microphonePress,
  microphoneRefused,
  microphoneSent,
  microphoneSession,
  type MicrophoneCommand,
  type MicrophoneReply,
  type MicrophoneState,
} from "./MicrophoneControl.ts";

const sessionOff = microphoneSession(MICROPHONE_IDLE, true);
const arming = microphoneSent(sessionOff, MICROPHONE_ARM);
const expiredArming = microphoneExpired(arming);
const on = microphoneAnswered(arming, "microphone.armed");
const disarming = microphoneSent(on, MICROPHONE_DISARM);
const expiredDisarming = microphoneExpired(disarming);

it("sends one arm for two presses before the Mac answers", () => {
  const first = microphonePress(microphoneSession(MICROPHONE_IDLE, true));
  expect(first.command).toBe(MICROPHONE_ARM);
  expect(first.state).toMatchObject({ phase: "arming" });

  // The second press reads the first press's pending state, not the old
  // publication, so it sends nothing.
  const second = microphonePress(first.state);
  expect(second.command).toBeNull();
  expect(second.state).toBe(first.state);
});

it("frees an unanswered command after the timeout but keeps it remembered", () => {
  const arming = microphonePress(microphoneSession(MICROPHONE_IDLE, true)).state;
  const expired = microphoneExpired(arming);
  expect(expired).toMatchObject({ phase: "arming", waiting: "expired" });
  expect(microphoneDisabled(expired)).toBe(false);
  // A late denial is still the arm's trust question, and the next tap re-arms.
  expect(microphoneRefused(expired)).toMatchObject({ phase: "off", notice: "needsTrust" });
  expect(microphonePress(expired).command).toBe(MICROPHONE_ARM);

  const on = microphoneAnswered(arming, "microphone.armed");
  const disarming = microphonePress(on).state;
  const expiredDisarm = microphoneExpired(disarming);
  expect(microphoneDisabled(expiredDisarm)).toBe(false);
  // A lost answer must not leave the icon off after the Mac had confirmed on.
  expect(microphonePress(expiredDisarm).command).toBe(MICROPHONE_DISARM);
});

it("names a trust question for a refusal that answers the arm", () => {
  const arming = microphonePress(microphoneSession(MICROPHONE_IDLE, true)).state;
  const refused = microphoneRefused(arming);
  expect(refused).toMatchObject({ phase: "off", notice: "needsTrust" });
  // The held publication keeps the trust line instead of turning it into a denial.
  expect(microphoneRefused(refused)).toBe(refused);
});

it("names a denial for a refused state nobody asked for", () => {
  const off = microphoneSession(MICROPHONE_IDLE, true);
  const refused = microphoneRefused(off);
  expect(refused).toMatchObject({ phase: "off", notice: "denied" });
  expect(microphoneRefused(refused)).toBe(refused);
});

const commandCases: ReadonlyArray<{
  readonly name: string;
  readonly state: MicrophoneState;
  readonly disabled: boolean;
  readonly command: MicrophoneCommand | null;
}> = [
  {
    name: "no session refuses a tap",
    state: MICROPHONE_IDLE,
    disabled: true,
    command: null,
  },
  {
    name: "off in session arms",
    state: sessionOff,
    disabled: false,
    command: MICROPHONE_ARM,
  },
  {
    name: "on in session disarms",
    state: on,
    disabled: false,
    command: MICROPHONE_DISARM,
  },
  {
    name: "arming while the Mac owns the wait refuses a tap",
    state: { ...arming, waiting: "mac" },
    disabled: true,
    command: null,
  },
  {
    name: "disarming while the Mac owns the wait refuses a tap",
    state: { ...disarming, waiting: "mac" },
    disabled: true,
    command: null,
  },
  {
    name: "arming after the wait expired arms again",
    state: expiredArming,
    disabled: false,
    command: MICROPHONE_ARM,
  },
  {
    name: "disarming after the wait expired disarms again",
    state: expiredDisarming,
    disabled: false,
    command: MICROPHONE_DISARM,
  },
];

it.each(commandCases)("$name", ({ state, disabled, command }) => {
  expect(microphoneDisabled(state)).toBe(disabled);
  expect(microphoneCommand(state)).toBe(command);
});

const pendingCases: ReadonlyArray<{
  readonly name: string;
  readonly state: MicrophoneState;
  readonly phase: MicrophoneState["phase"];
}> = [
  { name: "off", state: sessionOff, phase: "arming" },
  { name: "arming", state: arming, phase: "arming" },
  { name: "an expired arm", state: expiredArming, phase: "arming" },
  { name: "on", state: on, phase: "disarming" },
  { name: "disarming", state: disarming, phase: "disarming" },
  { name: "an expired disarm", state: expiredDisarming, phase: "disarming" },
];

it.each(pendingCases)("pending from $name hands the wait to the Mac", ({ state, phase }) => {
  const pending = microphonePending(state);
  expect(pending).toMatchObject({ phase, waiting: "mac", notice: null });
  expect(microphoneDisabled(pending)).toBe(true);
});

it("leaves a settled command alone when a stray timeout fires", () => {
  expect(microphoneExpired(sessionOff)).toBe(sessionOff);
  expect(microphoneExpired(on)).toBe(on);
});

it("starts a fresh wait when a tap follows an expired wait", () => {
  const retryArm = microphonePress(expiredArming);
  expect(retryArm.command).toBe(MICROPHONE_ARM);
  expect(retryArm.state).toMatchObject({ phase: "arming", waiting: null });
  expect(microphoneDisabled(retryArm.state)).toBe(true);

  const retryDisarm = microphonePress(expiredDisarming);
  expect(retryDisarm.command).toBe(MICROPHONE_DISARM);
  expect(retryDisarm.state).toMatchObject({ phase: "disarming", waiting: null });
  expect(microphoneDisabled(retryDisarm.state)).toBe(true);
});

it("ignores a command that does not belong to the current phase", () => {
  expect(microphoneSent(MICROPHONE_IDLE, MICROPHONE_ARM)).toBe(MICROPHONE_IDLE);
  expect(microphoneSent(sessionOff, MICROPHONE_DISARM)).toBe(sessionOff);
  expect(microphoneSent(on, MICROPHONE_ARM)).toBe(on);
  expect(microphoneSent(disarming, MICROPHONE_DISARM)).toBe(disarming);
});

it("names a denial for a refused state while live or disarming", () => {
  expect(microphoneRefused(on)).toMatchObject({ phase: "off", notice: "denied" });
  expect(microphoneRefused(disarming)).toMatchObject({ phase: "off", notice: "denied" });
});

const answerCases: ReadonlyArray<{
  readonly name: string;
  readonly state: MicrophoneState;
  readonly reply: MicrophoneReply;
  readonly expected: MicrophoneState;
  readonly same?: boolean;
}> = [
  {
    name: "a late armed after the timeout still turns on and clears the wait",
    state: expiredArming,
    reply: "microphone.armed",
    expected: { inSession: true, phase: "on", notice: null, waiting: null },
  },
  {
    name: "armed before an arm is not news",
    state: sessionOff,
    reply: "microphone.armed",
    expected: sessionOff,
    same: true,
  },
  {
    name: "armed while disarming cannot light the button",
    state: disarming,
    reply: "microphone.armed",
    expected: disarming,
    same: true,
  },
  {
    name: "needs-trust before an arm is not news",
    state: on,
    reply: "microphone.needs-trust",
    expected: on,
    same: true,
  },
  {
    name: "denied answers the arm with a denial",
    state: arming,
    reply: "microphone.denied",
    expected: { inSession: true, phase: "off", notice: "denied", waiting: null },
  },
  {
    name: "denied before an arm is not news",
    state: sessionOff,
    reply: "microphone.denied",
    expected: sessionOff,
    same: true,
  },
  {
    name: "stopped on a plain off is not news",
    state: sessionOff,
    reply: "microphone.stopped",
    expected: sessionOff,
    same: true,
  },
  {
    name: "stopped clears an expired arm",
    state: expiredArming,
    reply: "microphone.stopped",
    expected: { inSession: true, phase: "off", notice: "stopped", waiting: null },
  },
  {
    name: "replaced on a plain off is not news",
    state: sessionOff,
    reply: "microphone.replaced",
    expected: sessionOff,
    same: true,
  },
  {
    name: "replaced clears a live command",
    state: on,
    reply: "microphone.replaced",
    expected: { inSession: true, phase: "off", notice: "replaced", waiting: null },
  },
  {
    name: "an answer outside the session is ignored",
    state: MICROPHONE_IDLE,
    reply: "microphone.armed",
    expected: MICROPHONE_IDLE,
    same: true,
  },
];

it.each(answerCases)("$name", ({ state, reply, expected, same }) => {
  const next = microphoneAnswered(state, reply);
  if (same) expect(next).toBe(expected);
  else expect(next).toEqual(expected);
});
