/**
 * Regression vectors for the round-2 stale-action and offer-scoping guards.
 * Behaviour only: ownership, invalidation, confirmed labels, per-row offers.
 */

import { describe, expect, test } from "vite-plus/test";

import type { ConnectionState } from "../../../modules/appshare-mirror/src/index.ts";
import {
  isConnectionActionable,
  isDisplayOpeningBlocked,
  shouldInvalidatePending,
} from "./mirrorGuards.ts";

const MAC_A = "mac-a";
const connectedA: ConnectionState = {
  phase: "connected",
  macId: MAC_A,
  macName: "Studio",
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
      isConnectionActionable({ phase: "closed", macId: MAC_A, reason: "timeout" }, MAC_A),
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
        { phase: "closed", macId: MAC_A, reason: "userDisconnected" },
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

  test("a first-seen non-live connection for this Mac still invalidates", () => {
    // Only a brand-new *live* connect starts clean; a closed one could already
    // have retired something a pending action was scoped to.
    expect(
      shouldInvalidatePending(null, { phase: "closed", macId: MAC_A, reason: "timeout" }, MAC_A),
    ).toBe(true);
  });
});

describe("isDisplayOpeningBlocked", () => {
  test.each([
    // share still pending, room for the card -> refuses
    [true, true, true],
    // no room for the card, settled or not -> refuses
    [false, false, true],
    [true, false, true],
    // settled share and room -> admits
    [false, true, false],
  ])("isDisplayOpeningBlocked(pending=%s, room=%s) is %s", (pending, room, blocked) => {
    expect(isDisplayOpeningBlocked(pending, room)).toBe(blocked);
  });
});
