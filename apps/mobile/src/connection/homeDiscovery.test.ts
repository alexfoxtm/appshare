import { expect, it, vi } from "vite-plus/test";

import { observeHomeDiscovery, type HomeDiscoverySnapshot } from "./homeDiscovery";

const expo = vi.hoisted(() => ({ native: null as unknown }));
vi.mock("expo", () => ({ requireOptionalNativeModule: () => expo.native }));
vi.mock("react-native", () => ({ Platform: { OS: "ios" } }));

it("keeps unlock refreshes but drops late delivery and stop from a previous focus", () => {
  type Event = HomeDiscoverySnapshot & { token: string };
  const listeners: Array<(event: Event) => void> = [];
  const stop = vi.fn();
  expo.native = {
    addListener: (_name: string, listener: (event: Event) => void) => {
      listeners.push(listener);
      return { remove: vi.fn() };
    },
    startHomeDiscovery: () => String(listeners.length),
    stopHomeDiscovery: stop,
  };
  const first = vi.fn();
  const current = vi.fn();
  const release = observeHomeDiscovery(first);
  const dispose = observeHomeDiscovery(current);
  release();
  release();
  const denied = { phase: "policyDenied", names: [], unnamedCount: 0 } as const;
  const ready = { phase: "ready", names: ["AppShare on Mac Studio"], unnamedCount: 0 } as const;
  for (const notify of listeners) notify({ ...ready, token: "2" });
  for (const token of ["1", "2", "2"]) {
    for (const notify of listeners) notify({ ...denied, token });
  }
  expect(first).not.toHaveBeenCalled();
  expect(current.mock.calls).toEqual([[ready], [denied], [denied]]);
  dispose();
  expect(stop.mock.calls).toEqual([["1"], ["2"]]);
});

it("reports a missing native bridge without claiming permission denial", () => {
  expo.native = null;
  const listener = vi.fn();
  const dispose = observeHomeDiscovery(listener);
  expect(listener).toHaveBeenCalledWith({ phase: "unavailable", names: [], unnamedCount: 0 });
  dispose();
});
