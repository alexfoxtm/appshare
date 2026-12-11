import { expect, it } from "vite-plus/test";

import { SETTINGS_PAGE_TARGETS } from "../components/settings-page-targets";
import { appShareNetworkContentPadding } from "./appshareNetworkLayout";
import {
  accountStateOf,
  createAppShareNetworkManagement,
  type AppShareNetworkNative,
} from "./appshareNetworkManagement";

it("shows sign-out for a signed-in account and only reports sign-out after status agrees", async () => {
  const requests: string[] = [];
  const replies = [
    JSON.stringify({ ok: true, state: "running", account: "alex@example.com", name: "Galaxy" }),
    JSON.stringify({ ok: true, acknowledged: true }),
    JSON.stringify({ ok: true, state: "stopped", peers: [] }),
  ];
  const savedMacs: string[] = [];
  const native = {
    call: async (request: string) => {
      requests.push(request);
      return replies.shift() ?? JSON.stringify({ ok: false, error: "unexpected" });
    },
    getMacs: () => {
      savedMacs.push("getMacs");
      return "[]";
    },
    forgetPairing: () => {
      savedMacs.push("forgetPairing");
      return "{}";
    },
    resetPairings: () => {
      savedMacs.push("resetPairings");
      return "{}";
    },
  } satisfies AppShareNetworkNative & Record<string, unknown>;

  const management = createAppShareNetworkManagement(() => native);
  expect(management.isAvailable()).toBe(true);
  // The row's target must be a Settings page that the stack declares.
  expect(SETTINGS_PAGE_TARGETS).toContain("SettingsAppShareNetwork");
  // Galaxy right-rail layout: both sides keep a floor, the right inset wins.
  expect(appShareNetworkContentPadding({ top: 0, bottom: 0, left: 0, right: 0 })).toMatchObject({
    paddingLeft: 20,
    paddingRight: 20,
  });
  expect(appShareNetworkContentPadding({ top: 0, bottom: 34, left: 0, right: 48 })).toMatchObject({
    paddingBottom: 52,
    paddingRight: 48,
  });

  const read = await management.readStatus();
  expect(read).toEqual({
    kind: "status",
    status: { state: "running", account: "alex@example.com", name: "Galaxy" },
  });
  if (read.kind !== "status") throw new Error("expected status");
  expect(accountStateOf(read.status)).toBe("signed-in");

  const outcome = await management.signOut();
  expect(outcome.kind).toBe("signed-out");
  if (outcome.kind !== "signed-out") throw new Error("expected signed-out");
  expect(accountStateOf(outcome.status)).toBe("signed-out");

  // Exactly the allowlisted ops: no dir, role, peer or handle from JS.
  expect(requests).toEqual([
    JSON.stringify({ op: "status" }),
    JSON.stringify({ op: "logout" }),
    JSON.stringify({ op: "status" }),
  ]);
  // Signing out never wipes the saved Mac list.
  expect(savedMacs).toEqual([]);
});

it("reports unavailable or failed native without inventing an account or a sign-out", async () => {
  const absent = createAppShareNetworkManagement(() => undefined);
  expect(absent.isAvailable()).toBe(false);
  expect(await absent.readStatus()).toEqual({ kind: "unavailable" });
  expect(await absent.signOut()).toEqual({ kind: "unavailable" });

  const broken = createAppShareNetworkManagement(() => ({
    call: async (request: string) =>
      request === JSON.stringify({ op: "logout" })
        ? JSON.stringify({ ok: true, acknowledged: true })
        : "not-json",
  }));
  expect(broken.isAvailable()).toBe(true);

  const read = await broken.readStatus();
  expect(read.kind).toBe("failed");

  // A logout acknowledgement with an unreadable status is not a sign-out.
  const outcome = await broken.signOut();
  expect(outcome.kind).toBe("failed");
});
