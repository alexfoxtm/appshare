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
  microphoneDisabled,
  microphoneExpired,
  microphonePress,
  microphoneRefused,
  microphoneSession,
} from "./MicrophoneControl.ts";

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
