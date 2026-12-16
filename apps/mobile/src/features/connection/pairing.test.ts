import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";

import { appSharePairingErrorText } from "./pairing";

const generic = "Pairing didn't finish. Try again.";

describe("appSharePairingErrorText", () => {
  it.effect("is silent on cancel and on a busy native screen", () => {
    expect(appSharePairingErrorText("cancelled")).toBeNull();
    expect(appSharePairingErrorText("busy")).toBeNull();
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
    expect(appSharePairingErrorText("duplicate")).toBe("Check Saved Macs for this Mac.");
    expect(appSharePairingErrorText("re-pair-required")).toBe(
      "Forget the old pairing on this device before pairing again.",
    );
    expect(appSharePairingErrorText("unconfirmed")).toBe(
      "Pairing wasn’t confirmed here. Check Devices on your Mac and remove this device before trying a new code.",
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
