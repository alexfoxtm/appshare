import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";

import { isAppShareNetworkPairInput, unwrapPairingInput } from "./pairing";

const offer = "appshare://network-pair?v=1&node=mac-1&pin=482913&secret=s3cret";
const wrapped = `appshare://pair?pairingUrl=${encodeURIComponent(offer)}`;

describe("unwrapPairingInput", () => {
  it.effect("unwraps app links to the payload they carry", () => {
    expect(unwrapPairingInput(" https://mac.example#token=abc ")).toBe(
      "https://mac.example#token=abc",
    );
    expect(unwrapPairingInput(wrapped)).toBe(offer);
    expect(unwrapPairingInput("")).toBe("");
    return Effect.void;
  });
});

describe("isAppShareNetworkPairInput", () => {
  it.effect("refuses a plain, padded or wrapped AppShare offer", () => {
    expect(isAppShareNetworkPairInput(offer)).toBe(true);
    expect(isAppShareNetworkPairInput(` ${offer} `)).toBe(true);
    expect(isAppShareNetworkPairInput(wrapped)).toBe(true);
    expect(
      isAppShareNetworkPairInput(`appshare://pair?pairingUrl=${encodeURIComponent(wrapped)}`),
    ).toBe(true);
    return Effect.void;
  });

  it.effect("leaves ordinary pairing links and other app links alone", () => {
    expect(isAppShareNetworkPairInput("https://mac.example#token=abc")).toBe(false);
    expect(isAppShareNetworkPairInput("appshare://pair?pairingUrl=https%3A%2F%2Fmac.example")).toBe(
      false,
    );
    expect(isAppShareNetworkPairInput("appshare://threads?x=1")).toBe(false);
    expect(isAppShareNetworkPairInput("")).toBe(false);
    return Effect.void;
  });
});
