import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";

import { appSharePairingErrorText } from "./pairing";

const generic = "Pairing didn't finish. Try again.";
const known = [
  "busy",
  "anchor-required",
  "anchor-unavailable",
  "not-presentable",
  "duplicate",
  "re-pair-required",
  "unconfirmed",
  "unavailable",
  "refused-expired",
  "bridge-unavailable",
  "refused",
  "camera-unavailable",
  "denied",
] as const;

describe("appSharePairingErrorText", () => {
  it.effect("is silent only on a real cancel", () => {
    expect(appSharePairingErrorText("cancelled")).toBeNull();
    return Effect.void;
  });

  it.effect("gives every known code a specific text", () => {
    for (const code of known) {
      const text = appSharePairingErrorText(code);
      expect(text, code).not.toBeNull();
      expect(text, code).not.toBe(generic);
    }
    return Effect.void;
  });

  it.effect("never echoes an unknown native code", () => {
    for (const code of ["something-native", "invalid-reply", ""]) {
      expect(appSharePairingErrorText(code)).toBe(generic);
    }
    return Effect.void;
  });
});
