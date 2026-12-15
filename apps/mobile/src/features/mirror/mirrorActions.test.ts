/**
 * Regression vectors for the round-2 stale-action and offer-scoping guards.
 * Behaviour only: ownership, invalidation, confirmed labels, per-row offers.
 */

import { describe, expect, test } from "vite-plus/test";

import type {
  ConnectionState,
  ShareState,
  Sources,
} from "../../../modules/appshare-mirror/src/index.ts";
import {
  describeDisplayButton,
  describeShareTarget,
  isConnectionActionable,
  shouldInvalidatePending,
} from "./mirrorGuards.ts";
import { flattenOfferPages, isOfferActionable } from "./mirrorOffers.ts";

const sources: Sources = {
  screen: {
    offered: true,
    canControl: true,
    displays: [
      { id: "d1", name: "Studio Display" },
      { id: "d2", name: "Built-in" },
    ],
    currentDisplayId: "d2",
  },
  window: { offered: false },
  siblings: [],
};

const MAC_A = "mac-a";
const connectedA: ConnectionState = {
  phase: "connected",
  macId: MAC_A,
  macName: "Studio",
  route: "network",
};

describe("isConnectionActionable", () => {
  test("allows a live connection to this route's Mac", () => {
    expect(isConnectionActionable(connectedA, MAC_A)).toBe(true);
    expect(isConnectionActionable({ phase: "reconnecting", macId: MAC_A, attempt: 2 }, MAC_A)).toBe(
      true,
    );
  });

  test("denies a live connection to another Mac (never act on B)", () => {
    expect(isConnectionActionable(connectedA, "mac-b")).toBe(false);
  });

  test("denies non-live phases even for this Mac", () => {
    expect(isConnectionActionable({ phase: "idle" }, MAC_A)).toBe(false);
    expect(isConnectionActionable({ phase: "connecting", macId: MAC_A }, MAC_A)).toBe(false);
    expect(
      isConnectionActionable(
        { phase: "closed", macId: MAC_A, reason: "timeout", willRetry: false },
        MAC_A,
      ),
    ).toBe(false);
    expect(isConnectionActionable(null, MAC_A)).toBe(false);
  });
});

describe("shouldInvalidatePending", () => {
  test("keeps pending actions across benign transitions of the same Mac", () => {
    expect(
      shouldInvalidatePending(
        connectedA,
        { phase: "reconnecting", macId: MAC_A, attempt: 1 },
        MAC_A,
      ),
    ).toBe(false);
  });

  test("invalidates when another Mac takes the singleton", () => {
    expect(shouldInvalidatePending(connectedA, { ...connectedA, macId: "mac-b" }, MAC_A)).toBe(
      true,
    );
  });

  test("invalidates when the connection closes", () => {
    expect(
      shouldInvalidatePending(
        connectedA,
        { phase: "closed", macId: MAC_A, reason: "userDisconnected", willRetry: false },
        MAC_A,
      ),
    ).toBe(true);
  });

  test("a fresh connect for this route invalidates nothing pending", () => {
    expect(shouldInvalidatePending(null, connectedA, MAC_A)).toBe(false);
  });

  test("a first-seen foreign Mac invalidates", () => {
    expect(shouldInvalidatePending(null, { ...connectedA, macId: "mac-b" }, MAC_A)).toBe(true);
  });
});

describe("confirmed labels", () => {
  test("sharing a window labels the app and title, not the display", () => {
    const share: ShareState = {
      phase: "sharing",
      target: "window",
      app: "Safari",
      title: "Docs",
      picture: { width: 100, height: 100 },
    };
    expect(describeShareTarget(share, sources)).toBe("Safari — Docs");
    expect(describeDisplayButton(share, sources)).toBe("Safari");
  });

  test("sharing a screen labels the current display", () => {
    const share: ShareState = {
      phase: "sharing",
      target: "screen",
      displayId: "d2",
      picture: { width: 100, height: 100 },
    };
    expect(describeShareTarget(share, sources)).toBe("Built-in");
    expect(describeDisplayButton(share, sources)).toBe("Built-in");
  });

  test("no share falls back without guessing a display", () => {
    expect(describeShareTarget({ phase: "none" }, sources)).toBe("Mac screen");
    expect(describeShareTarget(null, sources)).toBe("Mac screen");
  });
});

describe("offer-scoped rows", () => {
  test("appended pages keep their own offerId", () => {
    const rows = flattenOfferPages([
      {
        offerId: "offer-1",
        phase: "ready",
        choices: [{ id: "c1", app: "Safari", title: "One", kind: "window" }],
      },
      {
        offerId: "offer-2",
        phase: "ready",
        choices: [{ id: "c1", app: "Safari", title: "Two", kind: "window" }],
      },
    ]);
    expect(rows.map((row) => [row.offerId, row.choice.title])).toEqual([
      ["offer-1", "One"],
      ["offer-2", "Two"],
    ]);
  });

  test("only ready offers are actionable", () => {
    expect(isOfferActionable("ready")).toBe(true);
    expect(isOfferActionable("available")).toBe(false);
    expect(isOfferActionable("pending")).toBe(false);
    expect(isOfferActionable("denied")).toBe(false);
  });
});
