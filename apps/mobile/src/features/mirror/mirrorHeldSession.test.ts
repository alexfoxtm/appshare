import { expect, it, vi } from "vite-plus/test";

const stored = vi.hoisted(() => new Map<string, string>());

vi.mock("expo-file-system", () => {
  class MemoryFile {
    readonly name: string;
    constructor(_directory: unknown, name: string) {
      this.name = name;
    }
    get parentDirectory() {
      return null;
    }
    get exists() {
      return stored.has(this.name);
    }
    create() {}
    async write(contents: string) {
      stored.set(this.name, contents);
    }
    moveSync(target: MemoryFile) {
      stored.set(target.name, stored.get(this.name) ?? "");
      stored.delete(this.name);
    }
    delete() {
      stored.delete(this.name);
    }
    async text() {
      return stored.get(this.name) ?? "";
    }
  }
  return { File: MemoryFile, Paths: { document: "/documents" } };
});

import {
  captureHeldMirrorSession,
  clearHeldMirrorSession,
  decodeHeldMirrorSession,
  HELD_MIRROR_HOLD_MS,
  heldMirrorSessionLive,
  loadHeldMirrorSession,
  saveHeldMirrorSession,
} from "./mirrorHeldSession";

const started = 1_000_000;
const held = {
  macId: "mac-1",
  intent: "window" as const,
  window: { choiceId: "w1", app: "Safari", title: "Apple" },
  startedAt: started,
  deadline: started + HELD_MIRROR_HOLD_MS,
};

it("captures only the non-secret return facts for a saved Mac", () => {
  const captured = captureHeldMirrorSession({
    macId: "  mac-1  ",
    intent: "window",
    window: { choiceId: "w1", app: "Safari", title: "Apple" },
    now: started,
  });
  expect(captured).toEqual(held);
  expect(captureHeldMirrorSession({ macId: " ", now: started })).toBeNull();
  // No key, address or account travels in the saved state.
  expect(Object.keys(JSON.parse(JSON.stringify(captured))).sort()).toEqual([
    "deadline",
    "intent",
    "macId",
    "startedAt",
    "window",
  ]);
});

it("is live only between its start and deadline", () => {
  expect(heldMirrorSessionLive(held, started - 1)).toBe(false);
  expect(heldMirrorSessionLive(held, started)).toBe(true);
  expect(heldMirrorSessionLive(held, held.deadline - 1)).toBe(true);
  expect(heldMirrorSessionLive(held, held.deadline)).toBe(false);
});

it("round-trips a capture and refuses a malformed one", () => {
  expect(decodeHeldMirrorSession(JSON.parse(JSON.stringify(held)))).toEqual(held);
  expect(decodeHeldMirrorSession(null)).toBeNull();
  expect(decodeHeldMirrorSession({})).toBeNull();
  expect(decodeHeldMirrorSession({ ...held, intent: "terminal" })).toBeNull();
  expect(decodeHeldMirrorSession({ ...held, macId: "" })).toBeNull();
  expect(decodeHeldMirrorSession({ ...held, deadline: started })).toBeNull();
  expect(decodeHeldMirrorSession({ ...held, startedAt: Number.NaN })).toBeNull();
  expect(decodeHeldMirrorSession({ ...held, window: { app: "Safari" } })).toBeNull();
  expect(decodeHeldMirrorSession({ ...held, window: null })).toEqual({ ...held, window: null });
});

it("saves, loads and clears the held Mirror", async () => {
  stored.clear();
  expect(await loadHeldMirrorSession()).toBeNull();
  await saveHeldMirrorSession(held);
  expect(await loadHeldMirrorSession()).toEqual(held);
  await clearHeldMirrorSession();
  expect(await loadHeldMirrorSession()).toBeNull();
});

it("ignores a file it cannot trust instead of resuming it", async () => {
  stored.clear();
  stored.set("mirror-held-session.json", "{not json");
  expect(await loadHeldMirrorSession()).toBeNull();
  stored.set("mirror-held-session.json", JSON.stringify({ ...held, intent: "other" }));
  expect(await loadHeldMirrorSession()).toBeNull();
});
