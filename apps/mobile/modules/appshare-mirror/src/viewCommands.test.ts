import { describe, expect, test, vi } from "vite-plus/test";

import type { AppShareMirrorViewHandle } from "./index.ts";

// The view facade only needs the module registry to answer "not linked" here:
// no native view exists in this environment.
vi.mock("expo", () => ({
  Platform: { OS: "android" },
  requireNativeView: () => () => null,
  requireOptionalNativeModule: () => null,
}));

describe("trackpadEvent command", () => {
  test("hands the native function separate x and y doubles, never one point object", async () => {
    const { getAppShareMirrorViewCommands } = await import("./index.ts");
    const received: unknown[][] = [];
    const view = {
      // The native view function's shape: phase, clock, surface width, x, y.
      trackpadEvent: (phase: string, time: number, surfaceWidth: number, x: number, y: number) => {
        received.push([phase, time, surfaceWidth, x, y]);
        return Promise.resolve();
      },
    } as unknown as AppShareMirrorViewHandle;
    await getAppShareMirrorViewCommands(view).trackpadEvent("move", 1.5, 300, 12, 34);
    expect(received).toEqual([["move", 1.5, 300, 12, 34]]);
    // Expo converts each argument to a Double: one object would reject the sample.
    const [, , , x, y] = received[0] ?? [];
    expect(typeof x).toBe("number");
    expect(typeof y).toBe("number");
  });
});
