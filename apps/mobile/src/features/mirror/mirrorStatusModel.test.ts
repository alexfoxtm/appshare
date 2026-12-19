/**
 * Vectors for `mirrorStatusModel`: every status the Mirror stage can show
 * today has its own kind and fixed local copy, and the in-picture chip exists
 * only while an initial start waits for its first frame.
 */

import { describe, expect, test } from "vite-plus/test";

import type { ConnectionState, Sources } from "../../../modules/appshare-mirror/src/index.ts";
import { describeCloseReason } from "./mirrorCopy.ts";
import {
  mirrorStatusModel,
  pendingShareStatus,
  startingWaitFor,
  windowWaitTimedOut,
  type MirrorStatusInput,
  type MirrorStatusKind,
  type MirrorWindowWait,
  type MirrorWindowWaitReason,
} from "./mirrorStatusModel.ts";

const MAC = "mac-a";
const connected: ConnectionState = {
  phase: "connected",
  macId: MAC,
  macName: "Studio",
};

const emptyCatalog: Sources = {
  screen: { offered: false, displays: [], canControl: false },
  window: { offered: false },
};

const base: MirrorStatusInput = {
  loading: false,
  connection: connected,
  share: { phase: "none" },
  error: null,
  foreignMac: false,
  closedReason: null,
  shareEndedReason: null,
  sources: null,
};

const fixtures: ReadonlyArray<readonly [MirrorStatusKind, MirrorStatusInput]> = [
  ["checking", { ...base, loading: true }],
  ["connecting", { ...base, connection: { phase: "connecting", macId: MAC } }],
  ["reconnecting", { ...base, connection: { phase: "reconnecting", macId: MAC, attempt: 2 } }],
  ["waitingForShare", base],
  [
    "windowWaiting",
    { ...base, share: null, windowWait: { app: "Safari", ageMs: 15_000, reason: null } },
  ],
  ["startingShare", { ...base, share: { phase: "starting", target: "screen" } }],
  [
    "closed",
    {
      ...base,
      connection: { phase: "closed", macId: MAC, reason: "timeout" },
      closedReason: "The Mac did not answer in time.",
    },
  ],
  ["foreign", { ...base, foreignMac: true }],
  ["error", { ...base, error: "Could not load the session. Some controls may be stale." }],
];

function fixture(kind: MirrorStatusKind): MirrorStatusInput {
  return fixtures.find(([candidate]) => candidate === kind)![1];
}

describe("mirrorStatusModel", () => {
  test("every live state has its own kind and the start line stays generic", () => {
    const kinds = fixtures.map(([expected, input]) => {
      const model = mirrorStatusModel(input);
      expect(model.kind).toBe(expected);
      return model.kind;
    });
    expect(new Set(kinds).size).toBe(fixtures.length);

    const starting = mirrorStatusModel(fixture("startingShare"));
    expect(starting.title).toBe("Starting the share…");
    expect(mirrorStatusModel(fixture("connecting")).title).not.toBe(
      mirrorStatusModel(fixture("waitingForShare")).title,
    );
  });

  test("a waiting route names the reason from the publication it holds", () => {
    const causes: ReadonlyArray<readonly [Sources, string]> = [
      [{ ...emptyCatalog, unavailable: "macLocked" }, "The Mac is locked."],
      [{ ...emptyCatalog, unavailable: "otherUserOnScreen" }, "Another user is on screen"],
      [emptyCatalog, "The Mac is not offering a mirror right now."],
    ];
    for (const [sources, title] of causes) {
      expect(mirrorStatusModel({ ...base, sources }).title).toBe(title);
      expect(
        mirrorStatusModel({
          ...base,
          connection: { phase: "connecting", macId: MAC },
          sources,
        }).title,
      ).toBe(title);
    }
    // A Mac that only offers its window picker is offering something: the
    // empty screen catalog alone must not read as "not offering".
    expect(
      mirrorStatusModel({
        ...base,
        sources: { ...emptyCatalog, window: { offered: false, devicePicker: true } },
      }).title,
    ).toBe("Waiting for the Mac to share…");
    // No publication — pre-offer getters, or a reconnect that cleared it —
    // never names a reason: a held empty catalog says "not offering", but
    // the substituted empty one says nothing.
    for (const connection of [
      { phase: "connecting", macId: MAC },
      { phase: "reconnecting", macId: MAC, attempt: 2 },
    ] as const) {
      const model = mirrorStatusModel({ ...base, connection, sources: null });
      expect(model.title).not.toBe("The Mac is not offering a mirror right now.");
    }
    expect(
      mirrorStatusModel({
        ...base,
        connection: { phase: "connecting", macId: MAC },
        sources: null,
      }).title,
    ).toBe("Connecting to the Mac…");
    // A native retry owns the line: neither a missing publication nor a held
    // one (empty or locked) may turn it into a Mac-side waiting cause.
    for (const sources of [
      null,
      emptyCatalog,
      { ...emptyCatalog, unavailable: "macLocked" as const },
    ]) {
      expect(
        mirrorStatusModel({
          ...base,
          connection: { phase: "reconnecting", macId: MAC, attempt: 2 },
          sources,
        }).title,
      ).toBe("Reconnecting… (attempt 2)");
    }
    expect(mirrorStatusModel(base).title).toBe("Waiting for the Mac to share…");
    // An admitted start is in flight, not a wait, so it never takes the cause.
    expect(
      mirrorStatusModel({
        ...base,
        share: { phase: "starting", target: "screen" },
        sources: { ...emptyCatalog, unavailable: "macLocked" },
      }).title,
    ).toBe("Starting the share…");
  });

  test("a native retry reads as reconnecting with its attempt, never as a close", () => {
    const reconnecting = mirrorStatusModel(fixture("reconnecting"));
    expect(reconnecting.kind).toBe("reconnecting");
    expect(reconnecting.title).toContain("Reconnecting");
    expect(reconnecting.title).toContain("2");
    expect(reconnecting.title).not.toContain("Waiting");
  });

  test("a start that gets no first picture states its wait, then stops sounding in progress", () => {
    expect([0, 4_999, 5_000, 14_999, 15_000, 65_000].map(startingWaitFor)).toEqual([
      "starting",
      "starting",
      "connected",
      "connected",
      "noPicture",
      "noPicture",
    ]);
    const start: MirrorStatusInput = {
      ...base,
      share: { phase: "starting", target: "screen" },
    };
    const titleAt = (startingForMs: number) => mirrorStatusModel({ ...start, startingForMs }).title;
    expect(titleAt(0)).toBe("Starting the share…");
    expect(titleAt(4_999)).toBe("Starting the share…");
    expect(titleAt(5_000)).toBe("The Mac is connected but hasn’t sent a picture yet.");
    expect(titleAt(14_999)).toBe("The Mac is connected but hasn’t sent a picture yet.");
    expect(titleAt(15_000)).toBe("The Mac isn’t sending a picture.");
    expect(titleAt(65_000)).toBe("The Mac isn’t sending a picture.");
    // Age never invents a Mac-side cause: only the Mac's own publication does.
    expect(titleAt(65_000)).not.toContain("locked");
    // A retained start on a connection that is not live keeps the plain line.
    expect(
      mirrorStatusModel({ ...start, connection: { phase: "idle" }, startingForMs: 65_000 }).title,
    ).toBe("Starting the share…");
    expect(
      mirrorStatusModel({
        ...start,
        startingForMs: 65_000,
        sources: { ...emptyCatalog, unavailable: "macLocked" },
      }).title,
    ).toBe("The Mac isn’t sending a picture.");
    // A picture that stopped changing is not this wait: the age changes nothing
    // once the share is up.
    expect(
      mirrorStatusModel({
        ...base,
        share: { phase: "sharing", target: "screen", picture: { width: 1, height: 1 } },
        startingForMs: 65_000,
      }).kind,
    ).not.toBe("startingShare");
  });

  test("a chosen window that sends nothing is named at 15 s, and a frame ends it", () => {
    const wait = (
      ageMs: number,
      reason: MirrorWindowWaitReason | null = null,
    ): MirrorWindowWait => ({ app: "Safari", ageMs, reason });

    // Under the deadline the ordinary line stands: no name, no actions.
    expect(windowWaitTimedOut(0)).toBe(false);
    expect(windowWaitTimedOut(14_999)).toBe(false);
    expect(windowWaitTimedOut(15_000)).toBe(true);
    for (const ageMs of [0, 14_999]) {
      const model = mirrorStatusModel({ ...base, share: null, windowWait: wait(ageMs) });
      expect(model.kind).toBe("waitingForShare");
      expect(model.title).toBe("Waiting for the Mac to share…");
    }

    // At the deadline the wait is named; the stage offers both ways out.
    const stalled = mirrorStatusModel({
      ...base,
      share: { phase: "starting", target: "window" },
      windowWait: wait(15_000),
    });
    expect(stalled.kind).toBe("windowWaiting");
    expect(stalled.title).toBe("Safari is not sending a picture yet");

    // The Mac's own reason wins as soon as it is present, over the timeout.
    const reasons: ReadonlyArray<readonly [MirrorWindowWaitReason, string]> = [
      ["minimized", "The window is minimized on the Mac."],
      ["otherSpace", "The window is on another Space on the Mac."],
      ["appHidden", "Safari is hidden on the Mac."],
    ];
    for (const [reason, title] of reasons) {
      const model = mirrorStatusModel({ ...base, share: null, windowWait: wait(1_000, reason) });
      expect(model.kind).toBe("windowWaiting");
      expect(model.title).toBe(title);
      expect(model.title).not.toBe("Safari is not sending a picture yet");
    }

    // The first frame clears it: even a stale wait cannot re-show the line.
    const frame: MirrorStatusInput = {
      ...base,
      share: {
        phase: "sharing",
        target: "window",
        app: "Safari",
        title: "Docs",
        picture: { width: 640, height: 480 },
      },
    };
    for (const windowWait of [null, wait(60_000), wait(60_000, "minimized")]) {
      const model = mirrorStatusModel({ ...frame, windowWait });
      expect(model.kind).not.toBe("windowWaiting");
      expect(model.title).not.toContain("Safari");
    }

    // A screen start or a dead link keeps its own line, never the window's.
    expect(
      mirrorStatusModel({
        ...base,
        share: { phase: "starting", target: "screen" },
        windowWait: wait(60_000),
      }).kind,
    ).not.toBe("windowWaiting");
    expect(
      mirrorStatusModel({ ...base, connection: { phase: "idle" }, windowWait: wait(60_000) }).kind,
    ).not.toBe("windowWaiting");
  });

  test.each([
    [
      "known name at the deadline",
      { app: "Safari", ageMs: 15_000, reason: null },
      "Safari is not sending a picture yet",
    ],
    [
      "known name on a long wait",
      { app: "Safari", ageMs: 65_000, reason: null },
      "Safari is not sending a picture yet",
    ],
    [
      "padded name is trimmed",
      { app: "  Safari  ", ageMs: 15_000, reason: null },
      "Safari is not sending a picture yet",
    ],
    [
      "blank name falls back",
      { app: "", ageMs: 15_000, reason: null },
      "The window is not sending a picture yet",
    ],
    [
      "whitespace name falls back on a long wait",
      { app: " \t ", ageMs: 65_000, reason: null },
      "The window is not sending a picture yet",
    ],
    [
      "minimized outranks a long wait",
      { app: "Safari", ageMs: 65_000, reason: "minimized" },
      "The window is minimized on the Mac.",
    ],
    [
      "other Space outranks a long wait",
      { app: "Safari", ageMs: 65_000, reason: "otherSpace" },
      "The window is on another Space on the Mac.",
    ],
    [
      "hidden app names the app",
      { app: "  Safari  ", ageMs: 65_000, reason: "appHidden" },
      "Safari is hidden on the Mac.",
    ],
    [
      "hidden blank app falls back",
      { app: "", ageMs: 15_000, reason: "appHidden" },
      "The app is hidden on the Mac.",
    ],
  ] as const)("window wait copy: %s", (_name, wait, title) => {
    const model = mirrorStatusModel({
      ...base,
      share: { phase: "starting", target: "window" },
      windowWait: wait,
    });
    expect(model.kind).toBe("windowWaiting");
    expect(model.title).toBe(title);
    if (wait.reason !== null) {
      expect(model.title).not.toBe(wait.reason);
      expect(model.title).not.toContain("otherSpace");
      expect(model.title).not.toContain("appHidden");
    }
  });

  test.each([
    ["none", { phase: "none" }],
    ["null", null],
    ["starting window", { phase: "starting", target: "window" }],
  ] as const)("a timed-out window wait names the window through share %s", (_name, share) => {
    const model = mirrorStatusModel({
      ...base,
      share,
      windowWait: { app: "Safari", ageMs: 65_000, reason: null },
    });
    expect(model.kind).toBe("windowWaiting");
    expect(model.title).toBe("Safari is not sending a picture yet");
  });

  test("never surfaces a bridge message and never leaves the pending chip behind", () => {
    const closed = mirrorStatusModel({
      ...base,
      connection: {
        phase: "closed",
        macId: MAC,
        reason: "timeout",
        message: "raw bridge detail",
      },
      closedReason: describeCloseReason("timeout"),
    });
    expect(closed.title).toBe("The Mac did not answer in time.");
    expect(closed.title).not.toContain("raw bridge detail");

    expect(pendingShareStatus({ phase: "starting", target: "window" })).toBe(true);
    expect(
      pendingShareStatus({ phase: "sharing", target: "screen", picture: { width: 1, height: 1 } }),
    ).toBe(false);
    expect(pendingShareStatus({ phase: "none" })).toBe(false);
    expect(pendingShareStatus(null)).toBe(false);
  });
});
