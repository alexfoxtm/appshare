import { expect, it, vi } from "vite-plus/test";

import type { TerminalSelection } from "../connection/terminalSelection";
import { HomeTerminalRegistry, terminalKey, type HomeTerminalNative } from "./homeTerminalRegistry";

const RECT = { x: 12, y: 96, width: 320, height: 480 };

function selection(
  owner: string,
  macId = "MACMACMACMACMAC1",
  revision = "rev-1",
): TerminalSelection {
  return { macId, revision, owner };
}

function fakeNative(overrides: Partial<HomeTerminalNative> = {}): HomeTerminalNative {
  return {
    available: true,
    reserve: vi.fn(() => true),
    cancel: vi.fn(),
    sendKey: vi.fn(async () => true),
    ...overrides,
  };
}

function openReserved(native: HomeTerminalNative, value: TerminalSelection) {
  const registry = new HomeTerminalRegistry(native);
  expect(registry.open(value)).toEqual({ kind: "opened", owner: value.owner, resumed: false });
  registry.setRect(value.owner, RECT);
  return registry;
}

it("reserves only once a real content rect exists", () => {
  const native = fakeNative();
  const registry = new HomeTerminalRegistry(native);
  const pressed = selection("owner-a");

  expect(registry.open(pressed)).toEqual({ kind: "opened", owner: "owner-a", resumed: false });
  expect(native.reserve).not.toHaveBeenCalled();
  expect(registry.getSnapshot().session?.reserved).toBe(false);

  registry.setRect("owner-a", { x: 0, y: 0, width: 0, height: 0 });
  expect(native.reserve).not.toHaveBeenCalled();

  registry.setRect("owner-a", RECT);
  expect(native.reserve).toHaveBeenCalledExactlyOnceWith(
    "owner-a",
    pressed.macId,
    pressed.revision,
  );
  expect(registry.getSnapshot().session).toMatchObject({
    key: terminalKey(pressed),
    owner: "owner-a",
    phase: "connecting",
    reserved: true,
    rect: RECT,
  });
});

it("resumes the same Mac and revision without reserving again", () => {
  const native = fakeNative();
  const registry = openReserved(native, selection("owner-a"));

  registry.detach("owner-a");
  const resumed = registry.open(selection("owner-b"));
  expect(resumed).toEqual({ kind: "opened", owner: "owner-a", resumed: true });
  expect(native.reserve).toHaveBeenCalledTimes(1);
  expect(registry.getSnapshot().session?.viewerActive).toBe(true);
});

it("refuses a different Mac while a terminal is live instead of stealing it", () => {
  const native = fakeNative();
  const registry = openReserved(native, selection("owner-a"));

  expect(registry.open(selection("owner-b", "MACMACMACMACMAC2", "rev-2"))).toEqual({
    kind: "refused",
    reason: "another-terminal",
  });
  expect(native.reserve).toHaveBeenCalledTimes(1);
  expect(registry.getSnapshot().session?.owner).toBe("owner-a");
});

it("replaces a pending terminal that holds nothing native yet", () => {
  const native = fakeNative();
  const registry = new HomeTerminalRegistry(native);
  registry.open(selection("owner-a"));

  expect(registry.open(selection("owner-b", "MACMACMACMACMAC2", "rev-2"))).toEqual({
    kind: "opened",
    owner: "owner-b",
    resumed: false,
  });
  expect(registry.getSnapshot().session?.owner).toBe("owner-b");
});

it("keeps the owner on blur and only gates the viewer", () => {
  const native = fakeNative();
  const registry = openReserved(native, selection("owner-a"));

  registry.detach("owner-a");
  expect(registry.getSnapshot().session).toMatchObject({ owner: "owner-a", viewerActive: false });
  expect(native.cancel).not.toHaveBeenCalled();

  registry.attach("owner-a");
  expect(registry.getSnapshot().session?.viewerActive).toBe(true);
  expect(native.cancel).not.toHaveBeenCalled();
});

it("ends only from the explicit trash", () => {
  const native = fakeNative();
  const registry = openReserved(native, selection("owner-a"));

  registry.detach("owner-a");
  expect(native.cancel).not.toHaveBeenCalled();

  registry.end("owner-a");
  expect(native.cancel).toHaveBeenCalledExactlyOnceWith("owner-a");
  expect(registry.getSnapshot()).toEqual({
    session: null,
    ended: { key: terminalKey(selection("owner-a")), phase: "closed" },
  });
});

it("updates the registry from status even while the viewer is hidden", () => {
  const native = fakeNative();
  const registry = openReserved(native, selection("owner-a"));
  registry.detach("owner-a");

  registry.receiveStatus({ owner: "owner-a", phase: "ready", modifier: "ctrl" });
  expect(registry.getSnapshot().session).toMatchObject({
    phase: "ready",
    modifier: "ctrl",
    viewerActive: false,
  });

  registry.receiveStatus({ owner: "owner-a", phase: "waiting" });
  expect(registry.getSnapshot().session?.phase).toBe("ready");

  registry.receiveStatus({ owner: "owner-a", phase: "ended" });
  expect(registry.getSnapshot().session).toBeNull();
  expect(registry.getSnapshot().ended).toEqual({
    key: terminalKey(selection("owner-a")),
    phase: "ended",
  });
});

it("ignores a status from another owner", () => {
  const native = fakeNative();
  const registry = openReserved(native, selection("owner-a"));
  registry.receiveStatus({ owner: "owner-b", phase: "ended" });
  expect(registry.getSnapshot().session?.owner).toBe("owner-a");
});

it("starts a fresh owner after the previous session ended", () => {
  const native = fakeNative();
  const registry = openReserved(native, selection("owner-a"));
  registry.receiveStatus({ owner: "owner-a", phase: "ended" });

  expect(registry.open(selection("owner-b"))).toEqual({
    kind: "opened",
    owner: "owner-b",
    resumed: false,
  });
  registry.setRect("owner-b", RECT);
  expect(native.reserve).toHaveBeenCalledTimes(2);
});

it("reports unavailable without a native bridge", () => {
  const registry = new HomeTerminalRegistry(fakeNative({ available: false }));
  expect(registry.open(selection("owner-a"))).toEqual({ kind: "unavailable" });
});

it("reports a failed start when the native owner cannot be reserved", () => {
  const native = fakeNative({ reserve: vi.fn(() => false) });
  const registry = new HomeTerminalRegistry(native);
  registry.open(selection("owner-a"));
  registry.setRect("owner-a", RECT);
  expect(registry.getSnapshot()).toEqual({
    session: null,
    ended: { key: terminalKey(selection("owner-a")), phase: "failed" },
  });
});

it("sends fixed keys only for the exact ready owner, in order", async () => {
  const native = fakeNative();
  const registry = openReserved(native, selection("owner-a"));

  await expect(registry.sendKey("owner-a", "up")).resolves.toBe(false);
  expect(native.sendKey).not.toHaveBeenCalled();

  registry.receiveStatus({ owner: "owner-a", phase: "ready" });
  await expect(registry.sendKey("owner-a", "up")).resolves.toBe(true);
  await expect(registry.sendKey("owner-a", "esc")).resolves.toBe(true);
  expect(native.sendKey).toHaveBeenNthCalledWith(1, "owner-a", 1, "up");
  expect(native.sendKey).toHaveBeenNthCalledWith(2, "owner-a", 2, "esc");
  await expect(registry.sendKey("owner-b", "tab")).resolves.toBe(false);
});

it("never resizes to a zero rect", () => {
  const registry = new HomeTerminalRegistry(fakeNative());
  registry.open(selection("owner-a"));
  registry.setRect("owner-a", { x: 0, y: 0, width: 0, height: 400 });
  expect(registry.getSnapshot().session?.rect).toBeNull();
});
