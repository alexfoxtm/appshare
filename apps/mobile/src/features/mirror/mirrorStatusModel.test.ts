/**
 * Vectors for `mirrorStatusModel`: every status the Mirror stage can show
 * today has its own kind and fixed local copy, and the in-picture chip exists
 * only while an initial start waits for its first frame.
 */

import { describe, expect, test } from "vite-plus/test";

import type { ConnectionState } from "../../../modules/appshare-mirror/src/index.ts";
import { describeCloseReason } from "./mirrorCopy.ts";
import {
  mirrorStatusModel,
  pendingShareStatus,
  type MirrorStatusInput,
  type MirrorStatusKind,
  type MirrorWaitingCause,
} from "./mirrorStatusModel.ts";

const MAC = "mac-a";
const connected: ConnectionState = {
  phase: "connected",
  macId: MAC,
  macName: "Studio",
  route: "network",
};

const base: MirrorStatusInput = {
  loading: false,
  connection: connected,
  share: { phase: "none" },
  error: null,
  foreignMac: false,
  closedReason: null,
  shareEndedReason: null,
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

  test("a waiting route names the reason the session already holds", () => {
    const causes: ReadonlyArray<readonly [MirrorWaitingCause, string]> = [
      ["macLocked", "The Mac is locked."],
      ["otherUser", "Another user is on screen"],
      ["notOffered", "The Mac is not offering a mirror right now."],
    ];
    for (const [cause, title] of causes) {
      expect(mirrorStatusModel({ ...base, waitingCause: cause }).title).toBe(title);
      expect(
        mirrorStatusModel({
          ...base,
          connection: { phase: "connecting", macId: MAC },
          waitingCause: cause,
        }).title,
      ).toBe(title);
    }
    // No cause keeps the generic lines, and an admitted start is in flight,
    // not a wait, so it never takes the cause.
    expect(mirrorStatusModel(base).title).toBe("Waiting for the Mac to share…");
    expect(
      mirrorStatusModel({
        ...base,
        connection: { phase: "connecting", macId: MAC },
      }).title,
    ).toBe("Connecting to the Mac…");
    expect(
      mirrorStatusModel({
        ...base,
        share: { phase: "starting", target: "screen" },
        waitingCause: "macLocked",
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
