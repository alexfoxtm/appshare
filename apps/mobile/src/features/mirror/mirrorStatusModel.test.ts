/**
 * Vectors for `mirrorStatusModel`: every status the Mirror stage can show
 * today has its own kind and fixed local copy, and the in-picture chip exists
 * only while an initial start waits for its first frame.
 */

import { describe, expect, test } from "vite-plus/test";

import type { ConnectionState, Sources } from "../../../modules/appshare-mirror/src/index.ts";
import type { MessageResolver } from "../../i18n/messages.ts";
import { describeCloseReason } from "./mirrorCopy.ts";
import {
  mirrorStatusModel,
  pendingShareStatus,
  type MirrorStatusInput,
  type MirrorStatusKind,
} from "./mirrorStatusModel.ts";

const MAC = "mac-a";
const connected: ConnectionState = {
  phase: "connected",
  macId: MAC,
  macName: "Studio",
  route: "network",
};

const emptyCatalog: Sources = {
  screen: { offered: false, displays: [], canControl: false },
  window: { offered: false },
  siblings: [],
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
  ["startingShare", { ...base, share: { phase: "starting", target: "screen" } }],
  [
    "closed",
    {
      ...base,
      connection: { phase: "closed", macId: MAC, reason: "timeout", willRetry: false },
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
  test("resolves its copy through the resolver it is given, not the module one", () => {
    // A language switch hands the stage a new resolver; the model must use it
    // even when its inputs did not change (the compiler memoizes on inputs).
    const resolve: MessageResolver = () => "RESOLVED";
    expect(mirrorStatusModel(fixture("checking"), resolve).title).toBe("RESOLVED");
    expect(mirrorStatusModel(fixture("waitingForShare"), resolve).title).toBe("RESOLVED");
    expect(
      mirrorStatusModel(
        { ...base, sources: { ...emptyCatalog, unavailable: "macLocked" } },
        resolve,
      ).title,
    ).toBe("RESOLVED");
  });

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
      expect(
        mirrorStatusModel({
          ...base,
          connection: { phase: "closed", macId: MAC, reason: "networkLost", willRetry: true },
          closedReason: "Lost the connection to the Mac.",
          sources,
        }).title,
      ).toBe("Reconnecting…");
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

    // A close that carries willRetry is the retry owner speaking, not a
    // terminal reason: no reason line and no manual-Retry framing.
    const willRetry = mirrorStatusModel({
      ...base,
      connection: { phase: "closed", macId: MAC, reason: "networkLost", willRetry: true },
      closedReason: describeCloseReason("networkLost"),
    });
    expect(willRetry.kind).toBe("reconnecting");
    expect(willRetry.title).toContain("Reconnecting");
    expect(willRetry.title).not.toContain("Lost the connection");
  });

  test("never surfaces a bridge message and never leaves the pending chip behind", () => {
    const closed = mirrorStatusModel({
      ...base,
      connection: {
        phase: "closed",
        macId: MAC,
        reason: "timeout",
        message: "raw bridge detail",
        willRetry: false,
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
