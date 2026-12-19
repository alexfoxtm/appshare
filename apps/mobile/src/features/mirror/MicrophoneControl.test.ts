/**
 * The microphone reducer: one command per tap, and an unanswered command
 * frees the button after its timeout instead of pinning it forever.
 */

import { expect, it } from "vite-plus/test";

import {
  MICROPHONE_ARM,
  MICROPHONE_IDLE,
  microphoneAnswered,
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

it("frees an unanswered command after the timeout, back to the last fact", () => {
  const arming = microphonePress(microphoneSession(MICROPHONE_IDLE, true)).state;
  expect(microphoneExpired(arming)).toMatchObject({ phase: "off" });

  const on = microphoneAnswered(arming, "microphone.armed");
  const disarming = microphonePress(on).state;
  expect(disarming.phase).toBe("disarming");
  // A lost answer must not leave the icon off after the Mac had confirmed on.
  expect(microphoneExpired(disarming)).toMatchObject({ phase: "on" });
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
