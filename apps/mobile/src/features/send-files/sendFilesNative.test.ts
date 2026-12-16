import { expect, it, vi } from "vite-plus/test";

import type { HomeFilesEvent } from "./sendFilesContract";

const expo = vi.hoisted(() => ({ native: null as unknown }));
vi.mock("expo", () => ({ requireOptionalNativeModule: () => expo.native }));

function nativeModule() {
  return {
    openHomeFiles: vi.fn(),
    pickHomeFiles: vi.fn(async () => ({ added: 1, refused: 0 })),
    removeHomeFile: vi.fn(),
    sendHomeFiles: vi.fn(),
    stopHomeFiles: vi.fn(),
    closeHomeFiles: vi.fn(),
    addListener: vi.fn(
      (_event: string, _listener: (event: HomeFilesEvent) => void) => ({ remove: vi.fn() }),
    ),
  };
}

it("checks availability per call and does not cache a miss", async () => {
  vi.resetModules();
  expo.native = null;
  const facade = await import("./sendFilesNative");
  expect(facade.isSendFilesAvailable()).toBe(false);
  await expect(facade.pickHomeFiles(1, "photos")).rejects.toBeInstanceOf(
    facade.SendFilesNativeUnavailableError,
  );

  const native = nativeModule();
  expo.native = native;
  expect(facade.isSendFilesAvailable()).toBe(true);
  facade.openHomeFiles(1, "mac", "rev");
  expect(native.openHomeFiles).toHaveBeenCalledWith(1, "mac", "rev");
  await facade.pickHomeFiles(1, "files");
  expect(native.pickHomeFiles).toHaveBeenCalledWith(1, "files");
});

it("subscribes to homeFiles snapshots and releases them", async () => {
  vi.resetModules();
  const native = nativeModule();
  expo.native = native;
  const facade = await import("./sendFilesNative");
  const listener = vi.fn();
  const unsubscribe = facade.subscribeHomeFiles(listener);

  const call = native.addListener.mock.calls[0];
  if (!call) throw new Error("no listener registered");
  const [eventName, delivered] = call;
  expect(eventName).toBe("homeFiles");
  delivered({ owner: 1, link: "ready", sending: false, items: [] });
  expect(listener).toHaveBeenCalledOnce();

  unsubscribe();
  const subscription = native.addListener.mock.results[0]?.value;
  expect(subscription?.remove).toHaveBeenCalledOnce();
});
