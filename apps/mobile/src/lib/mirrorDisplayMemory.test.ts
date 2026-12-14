/**
 * Removal-memory regressions: only a confirmed `forgotten` removal forgets
 * the Mac's remembered display, and a failed write rejects instead of
 * vanishing into a voided promise.
 */

import { expect, it, vi } from "vite-plus/test";

import {
  forgetMirrorDisplayAfterRemoval,
  shouldForgetMirrorDisplayOnRemoval,
  type MacRemovalStatus,
} from "./mirrorDisplayMemory";

type Memory = { readonly mirrorLastDisplayByMac?: Readonly<Record<string, string>> };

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
