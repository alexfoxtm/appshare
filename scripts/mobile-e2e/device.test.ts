import { describe, expect, it } from "@effect/vitest";

import type { SnapshotNode } from "./checks.ts";
import { captureArgs, isPhysicalDevice, pressWithFallback, sameShape } from "./device.ts";

const node = (fields: Partial<SnapshotNode> = {}): SnapshotNode => ({
  index: 0,
  label: "Open",
  rect: { x: 10, y: 20, width: 100, height: 40 },
  ...fields,
});

describe("sameShape", () => {
  it("rejects the Duo cover frame for the inner window", () => {
    // 466×678 is 0.687; 669×951 is 0.703. The 0.016 gap is wider than the threshold.
    expect(sameShape({ width: 466, height: 678 }, { width: 669, height: 951 })).toBe(false);
  });

  it("accepts the active window at another pixel density", () => {
    expect(sameShape({ width: 669, height: 951 }, { width: 1338, height: 1902 })).toBe(true);
  });
});

describe("pressWithFallback", () => {
  it("presses the selector and keeps it when the press succeeds", async () => {
    const presses: string[][] = [];
    const used = await pressWithFallback(
      async (args) => {
        presses.push([...args]);
      },
      "@e1",
      node(),
    );
    expect(used).toBe("selector");
    expect(presses).toEqual([["press", "@e1"]]);
  });

  it("presses the centre of the node's rect when the selector is refused", async () => {
    const presses: string[][] = [];
    const used = await pressWithFallback(
      async (args) => {
        presses.push([...args]);
        if (args[1] === "@e1") throw new Error("target refused");
      },
      "@e1",
      node(),
    );
    expect(used).toBe("rect");
    expect(presses).toEqual([
      ["press", "@e1"],
      ["press", "60", "40"],
    ]);
  });

  it("keeps the refusal when there is no rect to fall back on", async () => {
    await expect(
      pressWithFallback(
        async () => {
          throw new Error("target refused");
        },
        "@e1",
        { index: 0, label: "Open" },
      ),
    ).rejects.toThrow("target refused");
  });
});

describe("isPhysicalDevice", () => {
  it("reads a flattened open result: kind device with the device as a string is physical", () => {
    // open --json flattens the session: device is the name string, kind is its class.
    const opened = { device: "iPhone Duo", kind: "device" };
    expect(
      captureArgs("shot.png", { platform: "ios", physical: isPhysicalDevice(opened) }),
    ).toEqual(["screenshot", "shot.png"]);
  });

  it("keeps pixel density for a simulator", () => {
    const opened = { device: "iPad Pro", kind: "simulator" };
    expect(
      captureArgs("shot.png", { platform: "ios", physical: isPhysicalDevice(opened) }),
    ).toEqual(["screenshot", "shot.png", "--pixel-density", "2"]);
  });
});

describe("captureArgs", () => {
  it("asks for 2x on an iOS simulator", () => {
    expect(captureArgs("shot.png", { platform: "ios" })).toEqual([
      "screenshot",
      "shot.png",
      "--pixel-density",
      "2",
    ]);
  });

  it("leaves pixel density off a physical iOS device", () => {
    expect(captureArgs("shot.png", { platform: "ios", physical: true })).toEqual([
      "screenshot",
      "shot.png",
    ]);
  });

  it("names the runner backend and leaves density off it", () => {
    expect(
      captureArgs("shot.png", {
        platform: "ios",
        runner: true,
      }),
    ).toEqual(["screenshot", "shot.png", "--capture-backend", "runner"]);
  });

  it("never asks an Android device for iOS pixel density", () => {
    expect(captureArgs("shot.png", { platform: "android" })).toEqual(["screenshot", "shot.png"]);
  });
});
