import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";

import { readAppSharePairingOffer } from "./pairing";

describe("readAppSharePairingOffer", () => {
  it.effect("keeps the node, fingerprint and secret of a pasted AppShare offer", () => {
    const offer = "appshare://network-pair?v=1&node=mac-1&pin=482913&secret=s3cret";
    expect(readAppSharePairingOffer(offer)).toBe(offer);
    expect(readAppSharePairingOffer(" https://mac.example#token=abc ")).toBeNull();
    expect(readAppSharePairingOffer("")).toBeNull();
    return Effect.void;
  });
});
