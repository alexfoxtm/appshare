import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import type { ConnectionState, Mac } from "../../../modules/appshare-mirror/src/index.ts";
import { useSeenHomeMacIds } from "./useSeenHomeMacIds";

const STUDIO = "0123456789ABCDEF";
const MINI = "ABCDEFGHJKMNPQRS";

const harness = vi.hoisted(() => ({
  macs: [] as Mac[],
  connection: { phase: "idle" } as ConnectionState,
  navigation: { isFocused: () => true, addListener: () => () => {} },
}));

vi.mock("@react-navigation/native", () => ({
  useNavigation: () => harness.navigation,
}));

vi.mock("react-native", () => ({
  AppState: { currentState: "active", addEventListener: () => ({ remove: () => {} }) },
}));

vi.mock("../../../modules/appshare-mirror/src/index.ts", () => ({
  getAppShareMirror: () => ({
    getMacs: async () => harness.macs,
    getConnectionState: async () => harness.connection,
    addListener: () => ({ remove: () => {} }),
  }),
}));

function mac(overrides: Partial<Mac> & { readonly id: string }): Mac {
  return {
    name: "Mac",
    paired: true,
    online: true,
    routes: ["nearby"],
    ...overrides,
  };
}

async function readSeen() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  let seen: ReadonlySet<string> = new Set();
  function Probe() {
    seen = useSeenHomeMacIds();
    return null;
  }
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<Probe />);
  });
  await act(async () => {
    root.unmount();
  });
  return seen;
}

afterEach(() => {
  harness.macs = [];
  harness.connection = { phase: "idle" };
});

it("reports paired and online catalog rows by their IDs", async () => {
  harness.macs = [mac({ id: STUDIO, name: "Mac Studio" }), mac({ id: MINI, name: "Mac mini" })];
  expect([...(await readSeen())].sort()).toEqual([MINI, STUDIO].sort());
});

it("excludes unpaired rows, offline rows and malformed IDs", async () => {
  harness.macs = [
    mac({ id: STUDIO, paired: false }),
    mac({ id: MINI, online: false }),
    mac({ id: "Mac Studio" }),
    mac({ id: "" }),
  ];
  expect([...(await readSeen())]).toEqual([]);
});

it("never admits a name: an online row contributes only its own ID", async () => {
  harness.macs = [mac({ id: MINI, name: "Mac Studio" })];
  const seen = await readSeen();
  expect(seen.has(MINI)).toBe(true);
  expect(seen.has(STUDIO)).toBe(false);
});

it("reports the live authenticated route, but not a mere attempt or a closed one", async () => {
  harness.connection = {
    phase: "connected",
    macId: STUDIO,
    macName: "Mac Studio",
    route: "nearby",
  };
  expect([...(await readSeen())]).toEqual([STUDIO]);

  harness.connection = { phase: "reconnecting", macId: STUDIO, attempt: 1 };
  expect([...(await readSeen())]).toEqual([STUDIO]);

  harness.connection = { phase: "connecting", macId: STUDIO };
  expect([...(await readSeen())]).toEqual([]);

  harness.connection = { phase: "closed", macId: STUDIO, reason: "timeout", willRetry: false };
  expect([...(await readSeen())]).toEqual([]);
});

it("merges catalog sightings with the live route", async () => {
  harness.macs = [mac({ id: MINI })];
  harness.connection = { phase: "connected", macId: STUDIO, macName: "Studio", route: "network" };
  expect([...(await readSeen())].sort()).toEqual([MINI, STUDIO].sort());
});
