/**
 * Off-device fixture for the Mirror Spaces model: current, expired and
 * absent offers, malformed host data, the ownership-bound tap snapshot, the
 * admission-versus-switch split, the pane-width shortcut check and the
 * narrow/wide strip.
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
  capsuleSpacesModel,
  captureSpace,
  isLowercaseUUID,
  isSpaceId,
  isSpaceOwnership,
  requestSpace,
  showsStaleNote,
  spaceNumber,
  spacesMenuModel,
  spacesRowLayout,
  spacesShortcutFits,
  validSpaces,
} from "./mirrorSpaces.ts";

const REVISION = "6f1c2a5e-9b3d-4c8a-8f2e-1d4b6a8c0e2f";
const OWNERSHIP = "own-6f1c2a5e";

function offer(overrides: Partial<Spaces> = {}): Spaces {
  return { revision: REVISION, current: "2", ids: ["1", "2", "3"], consentSwitch: 1, ...overrides };
}

describe("validSpaces", () => {
  test("accepts the current offer and keeps Mission Control's order", () => {
    const parsed = validSpaces(offer({ ids: ["3", "1", "2"] }));
    expect(parsed).toEqual({
      revision: REVISION,
      current: "2",
      ids: ["3", "1", "2"],
      consentSwitch: 1,
    });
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

  test("rejects a sparse list instead of skipping its hole", () => {
    const holes = new Array<string>(3);
    holes[0] = "2";
    holes[2] = "1";
    expect(validSpaces(offer({ ids: holes, current: "2" }))).toBeNull();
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

  test("keeps only the Mac's exact switch marker", () => {
    expect(validSpaces(offer())?.consentSwitch).toBe(1);
    for (const other of [0, 2, undefined]) {
      expect(validSpaces(offer({ consentSwitch: other }))?.consentSwitch).toBeUndefined();
    }
  });
});

describe("id, revision and ownership predicates", () => {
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

  test("isSpaceOwnership accepts only a bounded non-empty opaque string", () => {
    expect(isSpaceOwnership(OWNERSHIP)).toBe(true);
    expect(isSpaceOwnership("")).toBe(false);
    expect(isSpaceOwnership("x".repeat(129))).toBe(false);
    expect(isSpaceOwnership(7)).toBe(false);
  });
});

describe("canOfferSpaces", () => {
  test("needs the native capability and a valid offer with somewhere to go", () => {
    expect(canOfferSpaces(offer(), true)).toBe(true);
    // A one-desktop offer is valid but has no choice, so no chooser.
    expect(canOfferSpaces(offer({ ids: ["2"] }), true)).toBe(false);
    // An older Mac does not mark the viewer: it would drop the tap, so no row.
    expect(canOfferSpaces(offer({ consentSwitch: undefined }), true)).toBe(false);
    expect(canOfferSpaces(offer({ consentSwitch: 0 }), true)).toBe(false);
  });

  test("hides without capability, without an offer, or with an invalid offer", () => {
    expect(canOfferSpaces(offer(), false)).toBe(false);
    expect(canOfferSpaces(offer(), undefined)).toBe(false);
    expect(canOfferSpaces(undefined, true)).toBe(false);
    expect(canOfferSpaces(offer({ current: "9" }), true)).toBe(false);
  });
});

describe("spacesMenuModel", () => {
  const base = {
    spaces: offer(),
    canSelect: true,
    ownership: OWNERSHIP,
    receiver: true,
  };

  test("shows the Mac's offer with no width input at all", () => {
    expect(spacesMenuModel(base)).toEqual({ current: 2, count: 3 });
    // The capsule shortcut can be width-starved; the menu row never is.
    expect(
      capsuleSpacesModel({
        ...base,
        availableWidth: 200,
        labels: true,
        fontScale: 1,
        zoomSwitch: true,
      }),
    ).toBeNull();
  });

  test("hides without a receiver, ownership or a valid marked offer", () => {
    expect(spacesMenuModel({ ...base, receiver: false })).toBeNull();
    expect(spacesMenuModel({ ...base, ownership: undefined })).toBeNull();
    expect(spacesMenuModel({ ...base, ownership: "" })).toBeNull();
    expect(spacesMenuModel({ ...base, spaces: undefined })).toBeNull();
    expect(spacesMenuModel({ ...base, spaces: offer({ consentSwitch: undefined }) })).toBeNull();
  });

  test("keeps the row during a switch, when canSelect is false, only for a listed space", () => {
    // The Mac's pending list keeps the desktops and the mark stays visible.
    expect(spacesMenuModel({ ...base, canSelect: false, switching: "3" })).toEqual({
      current: 2,
      count: 3,
    });
    // canSelect false with no switch gets no row: nothing could act.
    expect(spacesMenuModel({ ...base, canSelect: false })).toBeNull();
    // A mark for a space the offer no longer lists has no chip to mark.
    expect(spacesMenuModel({ ...base, canSelect: false, switching: "9" })).toBeNull();
  });
});

describe("captureSpace", () => {
  test("captures the displayed offer, desktop and opaque ownership", () => {
    const captured = captureSpace(offer(), "3", OWNERSHIP);
    expect(captured).toEqual({
      ownership: OWNERSHIP,
      revision: REVISION,
      current: "2",
      space: "3",
    });
    expect(Object.isFrozen(captured)).toBe(true);
  });

  test("refuses the current desktop, an unlisted id, bad ownership or an invalid offer", () => {
    expect(captureSpace(offer(), "2", OWNERSHIP)).toBeNull();
    expect(captureSpace(offer(), "9", OWNERSHIP)).toBeNull();
    expect(captureSpace(offer(), "3", undefined)).toBeNull();
    expect(captureSpace(offer(), "3", "")).toBeNull();
    expect(captureSpace(offer(), "3", "x".repeat(129))).toBeNull();
    expect(captureSpace(undefined, "3", OWNERSHIP)).toBeNull();
    // An unmarked offer is never acted on, even with everything else right.
    expect(captureSpace(offer({ consentSwitch: undefined }), "3", OWNERSHIP)).toBeNull();
  });
});

describe("requestSpace and admission", () => {
  test("hands off exactly kind, ownership, revision and space", () => {
    const request = requestSpace(captureSpace(offer(), "3", OWNERSHIP)!);
    expect(request).toEqual({
      kind: "selectSpace",
      ownership: OWNERSHIP,
      revision: REVISION,
      space: "3",
    });
    expect(Object.keys(request).sort()).toEqual(["kind", "ownership", "revision", "space"]);
    expect(Object.isFrozen(request)).toBe(true);
  });

  test("only a stale admission produces a note", () => {
    expect(showsStaleNote({ outcome: "stale" })).toBe(true);
    expect(showsStaleNote({ outcome: "sent" })).toBe(false);
    expect(showsStaleNote({ outcome: "unavailable" })).toBe(false);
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
    const layout = spacesRowLayout({ availableWidth: 288, count: 8 });
    expect(layout.scrolls).toBe(true);
    expect(layout.contentWidth).toBe(8 * 44 + 7 * 8 + 2 * 8);
  });

  test("a wide tablet fits the strip", () => {
    expect(spacesRowLayout({ availableWidth: 1024, count: 8 }).scrolls).toBe(false);
  });

  test("the full 32-desktop bound scrolls at any phone width", () => {
    expect(spacesRowLayout({ availableWidth: 351, count: MIRROR_SPACES_MAX }).scrolls).toBe(true);
  });

  test("degenerate widths clamp", () => {
    expect(spacesRowLayout({ availableWidth: Number.NaN, count: 2 })).toEqual({
      contentWidth: 112,
      scrolls: true,
    });
    expect(spacesRowLayout({ availableWidth: 288, count: 0 })).toEqual({
      contentWidth: 0,
      scrolls: false,
    });
  });

  test("Android's scaled chip width feeds the scroll decision", () => {
    expect(spacesRowLayout({ availableWidth: 335, count: 6, chipWidth: 48 }).scrolls).toBe(true);
    expect(spacesRowLayout({ availableWidth: 344, count: 6, chipWidth: 48 }).scrolls).toBe(false);
  });
});

describe("spacesShortcutFits", () => {
  test("fits where the owning pane proves room for the extra control", () => {
    // Tabletop deck and wide floating capsule.
    expect(
      spacesShortcutFits({
        availableWidth: 560,
        labels: true,
        zoomSwitch: true,
        spaceCount: 4,
      }),
    ).toBe(true);
    expect(
      spacesShortcutFits({
        availableWidth: 560,
        labels: false,
        zoomSwitch: false,
        spaceCount: 4,
      }),
    ).toBe(true);
  });

  test("stays out of a book side or compact capsule that would crowd Disconnect", () => {
    // Book posture: one unfolded half, even though the window is wide.
    expect(
      spacesShortcutFits({
        availableWidth: 300,
        labels: true,
        zoomSwitch: true,
        spaceCount: 4,
      }),
    ).toBe(false);
    // Compact phone with Fit on the bar.
    expect(
      spacesShortcutFits({
        availableWidth: 343,
        labels: false,
        zoomSwitch: true,
        spaceCount: 4,
      }),
    ).toBe(false);
    // A one-desktop offer has nothing to choose.
    expect(
      spacesShortcutFits({
        availableWidth: 560,
        labels: true,
        zoomSwitch: false,
        spaceCount: 1,
      }),
    ).toBe(false);
  });

  test("the input-mode switch shares the row's budget", () => {
    const base = {
      availableWidth: 560,
      labels: true,
      zoomSwitch: true,
      spaceCount: 4,
    };
    expect(spacesShortcutFits(base)).toBe(true);
    // The switch takes the room the shortcut was proven against.
    expect(spacesShortcutFits({ ...base, inputMode: true })).toBe(false);
    // A phone width never fits it beside the switch.
    expect(
      spacesShortcutFits({
        availableWidth: 361,
        labels: false,
        zoomSwitch: false,
        spaceCount: 2,
        inputMode: true,
      }),
    ).toBe(false);
  });
});

describe("capsuleSpacesModel (stage eligibility)", () => {
  const base = {
    spaces: offer(),
    canSelect: true,
    ownership: OWNERSHIP,
    receiver: true,
    availableWidth: 560,
    labels: true,
    fontScale: 1,
    zoomSwitch: true,
  };

  test("admits the shortcut where the pane fits under the conservative policy", () => {
    expect(capsuleSpacesModel(base)).toEqual({ current: 2, count: 3 });
    // Same pane without Fit has even more room.
    expect(capsuleSpacesModel({ ...base, zoomSwitch: false })).toEqual({
      current: 2,
      count: 3,
    });
  });

  test("large text, a compact cover, a book side or one desktop keeps R1's no-shortcut policy", () => {
    expect(capsuleSpacesModel({ ...base, fontScale: 2 })).toBeNull();
    expect(capsuleSpacesModel({ ...base, labels: false })).toBeNull();
    // Book: the pane, not the window, is what decides.
    expect(capsuleSpacesModel({ ...base, availableWidth: 313 })).toBeNull();
    expect(capsuleSpacesModel({ ...base, spaces: offer({ ids: ["2"] }) })).toBeNull();
  });

  test("the input-mode switch retires the shortcut instead of crowding Disconnect", () => {
    expect(capsuleSpacesModel(base)).toEqual({ current: 2, count: 3 });
    expect(capsuleSpacesModel({ ...base, inputMode: true })).toBeNull();
  });
});
