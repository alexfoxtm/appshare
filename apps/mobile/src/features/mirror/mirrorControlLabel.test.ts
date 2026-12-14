/**
 * Vectors for the honest input label: it says "Control" only for an active
 * grant on the exact presentation, and "View only" carries at most a known
 * reason. It holds no press, request or permission, so no vector can ask the
 * Mac for anything.
 */

import { describe, expect, test } from "vite-plus/test";

import { mirrorControlLabel, type MirrorControlLabelInput } from "./mirrorControlLabel.ts";

const sharedScreen: MirrorControlLabelInput = {
  picture: "screen",
  canControl: true,
  consent: undefined,
  readiness: "unavailable",
};

describe("mirrorControlLabel", () => {
  test("draws nothing before a picture is shared", () => {
    expect(mirrorControlLabel({ ...sharedScreen, picture: "none" })).toBeNull();
  });

  test("a shared picture with no control grant is view only", () => {
    const label = mirrorControlLabel({ ...sharedScreen, canControl: false });
    expect(label).toEqual({ mode: "viewOnly", reason: "hostNotAllowing" });
  });

  test("an active grant on this presentation is Control", () => {
    expect(
      mirrorControlLabel({
        ...sharedScreen,
        consent: "active",
        readiness: "active",
      }),
    ).toEqual({ mode: "control", reason: null });
  });

  test("a revoked grant drops back to view only without a new claim", () => {
    const active = mirrorControlLabel({
      ...sharedScreen,
      consent: "active",
      readiness: "active",
    });
    const revoked = mirrorControlLabel({
      ...sharedScreen,
      consent: "available",
      readiness: "available",
    });
    expect(active).toEqual({ mode: "control", reason: null });
    expect(revoked).toEqual({ mode: "viewOnly", reason: null });
  });

  test("an active consent on a stale presentation never reads as Control", () => {
    expect(
      mirrorControlLabel({
        ...sharedScreen,
        consent: "active",
        readiness: "unavailable",
      }),
    ).toEqual({ mode: "viewOnly", reason: null });
  });

  test("a window share is view only with its own reason", () => {
    expect(
      mirrorControlLabel({
        picture: "window",
        canControl: false,
        consent: undefined,
        readiness: "unavailable",
      }),
    ).toEqual({ mode: "viewOnly", reason: "windowShare" });
  });

  test("a window share with an active grant is still Control", () => {
    expect(
      mirrorControlLabel({
        picture: "window",
        canControl: true,
        consent: "active",
        readiness: "active",
      }),
    ).toEqual({ mode: "control", reason: null });
  });

  test("pending, in-flight and withdrawal states name what is happening", () => {
    expect(
      mirrorControlLabel({ ...sharedScreen, consent: "pending", readiness: "pending" }),
    ).toEqual({ mode: "viewOnly", reason: "waitingForMac" });
    expect(mirrorControlLabel({ ...sharedScreen, readiness: "requesting" })).toEqual({
      mode: "viewOnly",
      reason: "askingMac",
    });
    expect(mirrorControlLabel({ ...sharedScreen, readiness: "stopping" })).toEqual({
      mode: "viewOnly",
      reason: "stopping",
    });
  });

  test("a control-capable Mac with no grant is view only and claims no cause", () => {
    expect(mirrorControlLabel({ ...sharedScreen, consent: "available" })).toEqual({
      mode: "viewOnly",
      reason: null,
    });
  });

  test("carries only data: no press, request or permission", () => {
    const label = mirrorControlLabel({ ...sharedScreen, canControl: false });
    expect(label).not.toBeNull();
    expect(Object.values(label!).every((value) => typeof value !== "function")).toBe(true);
    expect(Object.keys(label!).sort()).toEqual(["mode", "reason"]);
  });
});
