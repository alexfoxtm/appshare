/**
 * Off-device fixture for the Mirror Spaces model: current, expired and
 * absent offers, malformed host data, the immutable tap capture, the
 * untouched-authorization confirmation and the narrow/wide strip.
 *
 * Keyboard and safe-area behaviour is the incumbent popover's and sheet's
 * (the popover clamps above the keyboard-aware capsule anchor and pads by
 * the safe-area bottom); the Spaces row adds no inset of its own, so only
 * its horizontal narrow/wide metrics are this file's to check.
 */

import { describe, expect, test } from "vite-plus/test";

import type { Spaces } from "../../../modules/appshare-mirror/src/index.ts";
import {
  MIRROR_SPACES_MAX,
  canOfferSpaces,
  captureSpace,
  confirmSpace,
  isLowercaseUUID,
  isSpaceId,
  spaceNumber,
  spacesRowLayout,
  validSpaces,
} from "./mirrorSpaces.ts";

const REVISION = "6f1c2a5e-9b3d-4c8a-8f2e-1d4b6a8c0e2f";
const NEXT_REVISION = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d";

function offer(overrides: Partial<Spaces> = {}): Spaces {
  return { revision: REVISION, current: "2", ids: ["1", "2", "3"], ...overrides };
}

describe("validSpaces", () => {
  test("accepts the current offer and keeps Mission Control's order", () => {
    const parsed = validSpaces(offer({ ids: ["3", "1", "2"] }));
    expect(parsed).toEqual({ revision: REVISION, current: "2", ids: ["3", "1", "2"] });
  });

  test("is absent when the host sends nothing", () => {
    expect(validSpaces(undefined)).toBeNull();
    expect(validSpaces(null)).toBeNull();
  });

  test("rejects a revision that is not a lowercase UUID", () => {
    expect(validSpaces(offer({ revision: REVISION.toUpperCase() }))).toBeNull();
    expect(validSpaces(offer({ revision: "not-a-uuid" }))).toBeNull();
  });

  test("rejects an empty, oversized, duplicate or currentless list", () => {
    expect(validSpaces(offer({ ids: [] }))).toBeNull();
    expect(
      validSpaces(
        offer({ ids: Array.from({ length: MIRROR_SPACES_MAX + 1 }, (_, i) => `${i + 1}`) }),
      ),
    ).toBeNull();
    expect(validSpaces(offer({ ids: ["1", "2", "2"] }))).toBeNull();
    expect(validSpaces(offer({ current: "9" }))).toBeNull();
  });

  test("accepts the 32-desktop bound", () => {
    const ids = Array.from({ length: MIRROR_SPACES_MAX }, (_, i) => `${i + 1}`);
    expect(validSpaces(offer({ ids, current: "32" }))?.ids).toHaveLength(MIRROR_SPACES_MAX);
  });

  test("rejects non-canonical ids instead of parsing them as numbers", () => {
    for (const bad of ["0", "01", "1.0", "-1", " 1", "1 ", "18446744073709551616", "abc"]) {
      expect(validSpaces(offer({ ids: [bad, "2"], current: "2" }))).toBeNull();
    }
  });

  test("accepts the UInt64 maximum exactly", () => {
    const parsed = validSpaces(offer({ ids: ["18446744073709551615", "2"], current: "2" }));
    expect(parsed?.ids[0]).toBe("18446744073709551615");
  });

  test("keeps ids that collide as JS numbers distinct", () => {
    // Both round to 9007199254740992 as a Number; as text they stay two.
    const ids = ["9007199254740993", "9007199254740992"] as const;
    const parsed = validSpaces(offer({ ids, current: ids[1] }));
    expect(parsed?.ids).toEqual(ids);
    expect(spaceNumber(parsed, ids[0])).toBe(1);
    expect(spaceNumber(parsed, ids[1])).toBe(2);
  });

  test("detaches the returned order from the native array", () => {
    const ids = ["1", "2", "3"];
    const parsed = validSpaces(offer({ ids }));
    expect(parsed).not.toBeNull();
    ids.push("4");
    expect(parsed?.ids).toEqual(["1", "2", "3"]);
  });
});

describe("id and revision predicates", () => {
  test("isSpaceId is canonical positive UInt64 text only", () => {
    expect(isSpaceId("1")).toBe(true);
    expect(isSpaceId("18446744073709551615")).toBe(true);
    expect(isSpaceId("18446744073709551616")).toBe(false);
    expect(isSpaceId("0")).toBe(false);
    expect(isSpaceId("007")).toBe(false);
    expect(isSpaceId(7)).toBe(false);
  });

  test("isLowercaseUUID matches the host's lowercase form", () => {
    expect(isLowercaseUUID(REVISION)).toBe(true);
    expect(isLowercaseUUID(REVISION.toUpperCase())).toBe(false);
    expect(isLowercaseUUID("00000000-0000-0000-0000-000000000000")).toBe(true);
  });
});

describe("canOfferSpaces", () => {
  test("needs both the native capability and a valid offer", () => {
    expect(canOfferSpaces(offer(), true)).toBe(true);
  });

  test("hides without capability, without an offer, or with a stale offer", () => {
    expect(canOfferSpaces(offer(), false)).toBe(false);
    expect(canOfferSpaces(offer(), undefined)).toBe(false);
    expect(canOfferSpaces(undefined, true)).toBe(false);
    expect(canOfferSpaces(offer({ current: "9" }), true)).toBe(false);
  });
});

describe("captureSpace", () => {
  test("captures the displayed revision, current desktop and chosen desktop", () => {
    const captured = captureSpace(offer(), "3");
    expect(captured).toEqual({ revision: REVISION, current: "2", space: "3" });
    expect(Object.isFrozen(captured)).toBe(true);
  });

  test("refuses the current desktop, an unlisted id or an invalid offer", () => {
    expect(captureSpace(offer(), "2")).toBeNull();
    expect(captureSpace(offer(), "9")).toBeNull();
    expect(captureSpace(undefined, "3")).toBeNull();
  });
});

describe("confirmSpace", () => {
  test("hands off the narrow selection once authorization is unchanged", () => {
    const selection = confirmSpace(captureSpace(offer(), "3")!, offer(), true);
    expect(selection).toEqual({ kind: "selectSpace", revision: REVISION, space: "3" });
    expect(Object.isFrozen(selection)).toBe(true);
  });

  test("carries no grant scope or display", () => {
    const selection = confirmSpace(captureSpace(offer(), "3")!, offer(), true);
    expect(Object.keys(selection ?? {}).sort()).toEqual(["kind", "revision", "space"]);
  });

  test("expires when the host publishes another revision", () => {
    expect(
      confirmSpace(captureSpace(offer(), "3")!, offer({ revision: NEXT_REVISION }), true),
    ).toBeNull();
  });

  test("expires when the shown desktop moved, even inside one revision", () => {
    expect(confirmSpace(captureSpace(offer(), "3")!, offer({ current: "1" }), true)).toBeNull();
  });

  test("expires when the chosen desktop became current or left the offer", () => {
    expect(confirmSpace(captureSpace(offer(), "3")!, offer({ current: "3" }), true)).toBeNull();
    expect(confirmSpace(captureSpace(offer(), "3")!, offer({ ids: ["2", "1"] }), true)).toBeNull();
  });

  test("fails closed when the capability or the live offer is gone", () => {
    expect(confirmSpace(captureSpace(offer(), "3")!, offer(), false)).toBeNull();
    expect(confirmSpace(captureSpace(offer(), "3")!, offer(), undefined)).toBeNull();
    expect(confirmSpace(captureSpace(offer(), "3")!, undefined, true)).toBeNull();
  });
});

describe("spaceNumber", () => {
  test("numbers by Mission Control order, never by parsing the id", () => {
    const huge = offer({ ids: ["18446744073709551615", "2"], current: "2" });
    expect(spaceNumber(huge, "18446744073709551615")).toBe(1);
    expect(spaceNumber(huge, "2")).toBe(2);
  });

  test("is null for an id outside the offer", () => {
    expect(spaceNumber(offer(), "9")).toBeNull();
    expect(spaceNumber(undefined, "1")).toBeNull();
  });
});

describe("spacesRowLayout", () => {
  test("narrow phone widths scroll instead of clipping or widening", () => {
    expect(spacesRowLayout({ availableWidth: 288, count: 8 }).scrolls).toBe(true);
    expect(spacesRowLayout({ availableWidth: 288, count: 8 }).contentWidth).toBe(8 * 44 + 7 * 8);
  });

  test("a wide tablet fits the strip", () => {
    expect(spacesRowLayout({ availableWidth: 1024, count: 8 }).scrolls).toBe(false);
  });

  test("the full 32-desktop bound scrolls at any phone width", () => {
    expect(spacesRowLayout({ availableWidth: 351, count: MIRROR_SPACES_MAX }).scrolls).toBe(true);
  });

  test("degenerate widths clamp", () => {
    expect(spacesRowLayout({ availableWidth: Number.NaN, count: 2 })).toEqual({
      contentWidth: 96,
      scrolls: true,
    });
    expect(spacesRowLayout({ availableWidth: 288, count: 0 })).toEqual({
      contentWidth: 0,
      scrolls: false,
    });
  });
});
