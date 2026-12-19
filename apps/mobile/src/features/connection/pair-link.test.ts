import { describe, expect, it } from "@effect/vitest";

import { pairLinkRequest } from "./pair-link";

const pairingUrl = "https://mac.example.test/pair#token=ABC123";
const link = (url: string, scheme = "appshare") =>
  `${scheme}://pair?pairingUrl=${encodeURIComponent(url)}`;

describe("pairLinkRequest", () => {
  it("reads a pair link on every AppShare channel scheme", () => {
    for (const scheme of ["appshare", "appshare-dev", "appshare-preview"]) {
      expect(pairLinkRequest(link(pairingUrl, scheme))).toEqual({
        kind: "pair",
        pairingUrl,
        host: "mac.example.test",
      });
    }
  });

  it("says why a pair link cannot be read instead of dropping it", () => {
    expect(pairLinkRequest("appshare://pair")).toMatchObject({ kind: "invalid" });
    expect(pairLinkRequest("appshare://pair?pairingUrl=")).toMatchObject({ kind: "invalid" });
    expect(pairLinkRequest("appshare://pair/other?pairingUrl=abc")).toMatchObject({
      kind: "invalid",
    });
    expect(pairLinkRequest(link("not a url"))).toMatchObject({ kind: "invalid" });
  });

  it("leaves other links to their own entry points", () => {
    expect(
      pairLinkRequest(`appshare://threads?pairingUrl=${encodeURIComponent(pairingUrl)}`),
    ).toEqual({ kind: "ignore" });
    expect(
      pairLinkRequest(`appshare://network-pair?pairingUrl=${encodeURIComponent(pairingUrl)}`),
    ).toEqual({ kind: "ignore" });
    expect(pairLinkRequest(`https://pair?pairingUrl=${encodeURIComponent(pairingUrl)}`)).toEqual({
      kind: "ignore",
    });
    expect(pairLinkRequest("not a url")).toEqual({ kind: "ignore" });
  });
});
