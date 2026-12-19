/**
 * Removal-memory regressions: only a confirmed `forgotten` removal forgets
 * the Mac's remembered display, quality and Fit/Fill picks in one store write,
 * and a failed write rejects instead of vanishing into a voided promise.
 */

import { expect, it, vi } from "vite-plus/test";

import {
  forgetMirrorDisplayAfterRemoval,
  shouldForgetMirrorDisplayOnRemoval,
  type MacRemovalStatus,
} from "./mirrorDisplayMemory";

type Memory = {
  readonly mirrorLastDisplayByMac?: Readonly<Record<string, string>>;
  readonly mirrorQualityByMac?: Readonly<Record<string, Readonly<Record<string, number>>>>;
  readonly mirrorZoomModeByMac?: Readonly<Record<string, "fit" | "fill">>;
};

it("forgets the remembered display only on a confirmed removal", () => {
  const statuses: MacRemovalStatus[] = [
    "forgotten",
    "stale",
    "managed-elsewhere",
    "storage-failure",
  ];
  expect(statuses.filter(shouldForgetMirrorDisplayOnRemoval)).toEqual(["forgotten"]);
});

it("drops the removed Mac's entry through the store", async () => {
  const patches: unknown[] = [];
  const updatePreferences = vi.fn((transform: (current: Memory) => unknown) => {
    patches.push(transform({ mirrorLastDisplayByMac: { "mac-a": "d1", "mac-b": "d9" } }));
    return Promise.resolve();
  });
  expect(await forgetMirrorDisplayAfterRemoval({ macId: "mac-a", updatePreferences })).toBe(true);
  expect(updatePreferences).toHaveBeenCalledOnce();
  expect(patches).toEqual([{ mirrorLastDisplayByMac: { "mac-b": "d9" } }]);
});

it("drops the removed Mac's display, quality and Fit/Fill in a single store write", async () => {
  const patches: unknown[] = [];
  const updatePreferences = vi.fn((transform: (current: Memory) => unknown) => {
    patches.push(
      transform({
        mirrorLastDisplayByMac: { "mac-a": "d1", "mac-b": "d9" },
        mirrorQualityByMac: { "mac-a": { maxFPS: 120 }, "mac-b": { maxFPS: 60 } },
        mirrorZoomModeByMac: { "mac-a": "fill", "mac-b": "fit" },
      }),
    );
    return Promise.resolve();
  });
  expect(await forgetMirrorDisplayAfterRemoval({ macId: "mac-a", updatePreferences })).toBe(true);
  expect(updatePreferences).toHaveBeenCalledOnce();
  expect(patches).toEqual([
    {
      mirrorLastDisplayByMac: { "mac-b": "d9" },
      mirrorQualityByMac: { "mac-b": { maxFPS: 60 } },
      mirrorZoomModeByMac: { "mac-b": "fit" },
    },
  ]);
});

it("drops a quality-only entry and reports it as forgotten", async () => {
  const patches: unknown[] = [];
  const updatePreferences = vi.fn((transform: (current: Memory) => unknown) => {
    patches.push(
      transform({
        mirrorLastDisplayByMac: { "mac-b": "d9" },
        mirrorQualityByMac: { "mac-a": { maxFPS: 120 } },
      }),
    );
    return Promise.resolve();
  });
  expect(await forgetMirrorDisplayAfterRemoval({ macId: "mac-a", updatePreferences })).toBe(true);
  expect(patches).toEqual([{ mirrorQualityByMac: {} }]);
});

it.each([
  {
    name: "drops a Fit/Fill-only entry and keeps another Mac's",
    current: { mirrorZoomModeByMac: { "mac-a": "fill", "mac-b": "fit" } },
    expectedPatch: { mirrorZoomModeByMac: { "mac-b": "fit" } },
    forgotten: true,
  },
  {
    name: "writes nothing when the Mac has no entry in any map",
    current: {
      mirrorLastDisplayByMac: { "mac-b": "d9" },
      mirrorQualityByMac: { "mac-b": { maxFPS: 60 } },
      mirrorZoomModeByMac: { "mac-b": "fit" },
    },
    expectedPatch: {},
    forgotten: false,
  },
])("forgetMirrorDisplayAfterRemoval $name", async ({ current, expectedPatch, forgotten }) => {
  const patches: unknown[] = [];
  const updatePreferences = vi.fn((transform: (current: Memory) => unknown) => {
    patches.push(transform(current));
    return Promise.resolve();
  });
  expect(await forgetMirrorDisplayAfterRemoval({ macId: "mac-a", updatePreferences })).toBe(
    forgotten,
  );
  expect(updatePreferences).toHaveBeenCalledOnce();
  expect(patches).toEqual([expectedPatch]);
});

it("writes nothing when nothing was remembered", async () => {
  const patches: unknown[] = [];
  const updatePreferences = vi.fn((transform: (current: Memory) => unknown) => {
    patches.push(transform({ mirrorLastDisplayByMac: { "mac-b": "d9" } }));
    return Promise.resolve();
  });
  expect(await forgetMirrorDisplayAfterRemoval({ macId: "mac-a", updatePreferences })).toBe(false);
  expect(patches).toEqual([{}]);
});

it("rejects a failed write instead of swallowing it", async () => {
  const updatePreferences = vi.fn(() => Promise.reject(new Error("storage offline")));
  await expect(
    forgetMirrorDisplayAfterRemoval({ macId: "mac-a", updatePreferences }),
  ).rejects.toThrow("storage offline");
  expect(updatePreferences).toHaveBeenCalledOnce();
});
