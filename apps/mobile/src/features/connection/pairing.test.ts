import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";

import { m } from "../../i18n/messages";
import {
  appSharePairingErrorText,
  isPairingPathToggleDisabled,
  savedMacPairingAction,
  savedMacPairingMessages,
} from "./pairing";

const generic = "Pairing didn't finish. Try again.";

describe("appSharePairingErrorText", () => {
  it.effect("is silent only on a real cancel", () => {
    expect(appSharePairingErrorText("cancelled")).toBeNull();
    expect(appSharePairingErrorText("busy")).toBe(
      "Another pairing screen is open. Close it and try again.",
    );
    return Effect.void;
  });

  it.effect("gives every anchor refusal fixed copy", () => {
    for (const code of ["anchor-required", "anchor-unavailable", "not-presentable"]) {
      const text = appSharePairingErrorText(code);
      expect(text).toBe("Couldn't open the scanner here. Try again.");
      expect(text).not.toContain(code);
    }
    return Effect.void;
  });

  it.effect("names the saved Mac, the old pairing, and the Mac after a lost answer", () => {
    // Both paths read this one wording, so the test reads it from its source.
    expect(appSharePairingErrorText("duplicate")).toBe(m(savedMacPairingMessages.duplicate));
    expect(appSharePairingErrorText("re-pair-required")).toBe(
      m(savedMacPairingMessages["re-pair-required"]),
    );
    expect(appSharePairingErrorText("unconfirmed")).toBe(
      "Check your Mac: pairing wasn’t confirmed here. Remove this device on the Mac before trying a new code.",
    );
    expect(appSharePairingErrorText("unavailable")).toContain("forget a Mac you don't use");
    return Effect.void;
  });

  it.effect("offers an action only for a saved or stale Mac", () => {
    const cases = [
      ["duplicate", "show-saved"],
      ["re-pair-required", "forget-old"],
      ["refused", null],
      ["something-native", null],
      ["timeout", null],
    ] as const;
    for (const [code, action] of cases) {
      expect(savedMacPairingAction(code), code).toBe(action);
    }
    return Effect.void;
  });

  it.effect("separates an expired code, an unreachable network and a refused Mac", () => {
    expect(appSharePairingErrorText("refused-expired")).toBe(
      "The code expired. Show a new code on your Mac.",
    );
    expect(appSharePairingErrorText("bridge-unavailable")).toContain("AppShare Network");
    expect(appSharePairingErrorText("refused")).toBe("Your Mac refused the pairing. Try again.");
    expect(appSharePairingErrorText("busy")).toBe(
      "Another pairing screen is open. Close it and try again.",
    );
    expect(appSharePairingErrorText("camera-unavailable")).toContain("camera");
    expect(appSharePairingErrorText("denied")).toBe(
      "Pairing was denied. Check both screens and try again.",
    );
    return Effect.void;
  });

  it.effect("never echoes an unknown native code", () => {
    expect(appSharePairingErrorText("something-native")).toBe(generic);
    expect(appSharePairingErrorText("invalid-reply")).toBe(generic);
    expect(appSharePairingErrorText("")).toBe(generic);
    return Effect.void;
  });
});

describe("isPairingPathToggleDisabled", () => {
  it.effect("disables the path toggles while a pairing runs, on either route", () => {
    expect(isPairingPathToggleDisabled({ pending: "local", closing: false })).toBe(true);
    expect(isPairingPathToggleDisabled({ pending: "network", closing: false })).toBe(true);
    return Effect.void;
  });

  it.effect("disables them while the sheet closes", () => {
    expect(isPairingPathToggleDisabled({ pending: null, closing: true })).toBe(true);
    return Effect.void;
  });

  it.effect("enables them once the pairing failed or was cancelled", () => {
    expect(isPairingPathToggleDisabled({ pending: null, closing: false })).toBe(false);
    return Effect.void;
  });
});
