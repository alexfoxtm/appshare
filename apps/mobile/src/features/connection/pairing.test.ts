import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";

import {
  appSharePairingErrorText,
  assemblePairingUrl,
  extractPairingUrlFromQrPayload,
  isAppShareNetworkPairInput,
  PairingOfferRefusedError,
  pairingFieldValue,
  parsePairingUrl,
  unwrapPairingInput,
} from "./pairing";

const offer = "appshare://network-pair?v=1&node=mac-1&pin=482913&secret=s3cret";
const wrapped = `appshare://pair?pairingUrl=${encodeURIComponent(offer)}`;
const nest = (value: string, depth: number): string =>
  depth === 0 ? value : `appshare://pair?pairingUrl=${encodeURIComponent(nest(value, depth - 1))}`;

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
    expect(isAppShareNetworkPairInput(nest(offer, 2))).toBe(true);
    return Effect.void;
  });

  it.effect("refuses a depth-exhausted or malformed wrapper", () => {
    expect(isAppShareNetworkPairInput(nest("https://mac.example#token=abc", 4))).toBe(true);
    expect(isAppShareNetworkPairInput("appshare://pair?pairingUrl=")).toBe(true);
    expect(isAppShareNetworkPairInput("appshare://pair")).toBe(true);
    return Effect.void;
  });

  it.effect("leaves ordinary pairing links and other app links alone", () => {
    expect(isAppShareNetworkPairInput("https://mac.example#token=abc")).toBe(false);
    expect(isAppShareNetworkPairInput("appshare://pair?pairingUrl=https%3A%2F%2Fmac.example")).toBe(
      false,
    );
    expect(isAppShareNetworkPairInput(nest("https://mac.example#token=abc", 3))).toBe(false);
    expect(isAppShareNetworkPairInput("appshare://threads?x=1")).toBe(false);
    expect(isAppShareNetworkPairInput("ABC123")).toBe(false);
    expect(isAppShareNetworkPairInput("")).toBe(false);
    return Effect.void;
  });
});

describe("pairingFieldValue", () => {
  it.effect("keeps ordinary text and refuses an offer in either field", () => {
    expect(pairingFieldValue("https://mac.example#token=abc")).toBe(
      "https://mac.example#token=abc",
    );
    expect(pairingFieldValue("ABC123")).toBe("ABC123");
    expect(pairingFieldValue(offer)).toBeNull();
    expect(pairingFieldValue(wrapped)).toBeNull();
    expect(pairingFieldValue(nest(offer, 4))).toBeNull();
    expect(pairingFieldValue(`prefix ${offer}`)).toBeNull();
    // Standalone encoded forms and offers nested in an ordinary URL are refused
    // too, so neither field can retain them.
    expect(pairingFieldValue(encodeURIComponent(offer))).toBeNull();
    expect(pairingFieldValue(encodeURIComponent(encodeURIComponent(offer)))).toBeNull();
    expect(pairingFieldValue(`https://mac.example/#token=${offer}`)).toBeNull();
    expect(
      pairingFieldValue(
        `appshare://pair?pairingUrl=${encodeURIComponent("https://mac.example")}&pairingUrl=${encodeURIComponent(offer)}`,
      ),
    ).toBeNull();
    expect(pairingFieldValue("100% done")).toBe("100% done");
    expect(pairingFieldValue("")).toBe("");
    return Effect.void;
  });
});

describe("assemblePairingUrl", () => {
  it.effect("keeps ordinary address and code entry", () => {
    expect(assemblePairingUrl("https://mac.example#token=abc", "")).toEqual({
      _tag: "url",
      url: "https://mac.example/#token=abc",
    });
    expect(assemblePairingUrl("mac.example", "ABC123")).toEqual({
      _tag: "url",
      url: "https://mac.example/#token=ABC123",
    });
    expect(assemblePairingUrl("", "ABC123")).toEqual({ _tag: "empty" });
    return Effect.void;
  });

  it.effect("refuses an offer in the address or the code field before assembly", () => {
    expect(assemblePairingUrl(offer, "")).toEqual({ _tag: "refused" });
    expect(assemblePairingUrl(wrapped, "")).toEqual({ _tag: "refused" });
    expect(assemblePairingUrl(nest(offer, 4), "")).toEqual({ _tag: "refused" });
    expect(assemblePairingUrl("https://mac.example", offer)).toEqual({ _tag: "refused" });
    expect(assemblePairingUrl("https://mac.example", `x ${offer}`)).toEqual({
      _tag: "refused",
    });
    expect(assemblePairingUrl("https://mac.example", encodeURIComponent(offer))).toEqual({
      _tag: "refused",
    });
    return Effect.void;
  });
});

describe("parse and extract refuse offers", () => {
  it.effect("parsePairingUrl throws the fixed refusal", () => {
    expect(() => parsePairingUrl(offer)).toThrow(PairingOfferRefusedError);
    expect(() => parsePairingUrl(nest(offer, 4))).toThrow(PairingOfferRefusedError);
    expect(parsePairingUrl("https://mac.example#token=abc")).toEqual({
      host: "https://mac.example",
      code: "abc",
    });
    return Effect.void;
  });

  it.effect("extractPairingUrlFromQrPayload refuses the offer before returning it", () => {
    expect(() => extractPairingUrlFromQrPayload(offer)).toThrow(PairingOfferRefusedError);
    expect(() =>
      extractPairingUrlFromQrPayload(`appshare://pair?pairingUrl=${encodeURIComponent(offer)}`),
    ).toThrow(PairingOfferRefusedError);
    expect(() =>
      extractPairingUrlFromQrPayload(
        `appshare://pair?pairingUrl=${encodeURIComponent(nest(offer, 4))}`,
      ),
    ).toThrow(PairingOfferRefusedError);
    expect(extractPairingUrlFromQrPayload("https://mac.example#token=abc")).toBe(
      "https://mac.example#token=abc",
    );
    return Effect.void;
  });
});

describe("appSharePairingErrorText", () => {
  it.effect("is fixed per safe code, silent on cancel, generic otherwise", () => {
    expect(appSharePairingErrorText("cancelled")).toBeNull();
    expect(appSharePairingErrorText("busy")).toContain("busy");
    expect(appSharePairingErrorText("refused-busy")).toContain("busy");
    expect(appSharePairingErrorText("refused-declined")).toContain("declined");
    expect(appSharePairingErrorText("refused")).toContain("refused");
    expect(appSharePairingErrorText("pairing-unavailable")).toContain("available");
    expect(appSharePairingErrorText("something-native")).toBe("Pairing didn't finish. Try again.");
    return Effect.void;
  });
});
