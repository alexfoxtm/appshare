/**
 * Vectors for `classifyMirrorProblem`: one per failure class, the precedence
 * between them, and the action each maps to. Every input is plain state the
 * route already holds; the classifier never probes.
 */

import { describe, expect, test } from "vite-plus/test";

import type {
  CloseReason,
  ConnectionState,
  ShareState,
  Sources,
} from "../../../modules/appshare-mirror/src/index.ts";
import {
  classifyMirrorProblem,
  type MirrorProblem,
  type MirrorProblemInput,
  type MirrorProblemKind,
} from "./mirrorDiagnosis";

const MAC = "mac-a";

const connected: ConnectionState = {
  phase: "connected",
  macId: MAC,
  macName: "Studio",
};

function closed(reason: CloseReason): ConnectionState {
  return { phase: "closed", macId: MAC, reason };
}

const base: MirrorProblemInput = {
  connection: connected,
  sources: {
    screen: {
      offered: true,
      displays: [{ id: "d1", name: "Studio Display" }],
      canControl: true,
    },
    window: { offered: true },
  },
  share: { phase: "sharing", target: "screen", picture: { width: 100, height: 100 } },
  control: "active",
  savedMac: { state: "saved", source: "wifi" },
  discovery: { phase: "ready", names: ["AppShare on Studio"], unnamedCount: 0 },
  permissions: {
    screenRecording: "granted",
    accessibility: "granted",
    localNetwork: "granted",
  },
  macVersion: null,
  clientVersion: null,
};

function classify(patch: Partial<MirrorProblemInput>): MirrorProblem | null {
  return classifyMirrorProblem({ ...base, ...patch });
}

function problem(patch: Partial<MirrorProblemInput>): MirrorProblem {
  const result = classify(patch);
  if (result === null) throw new Error("expected a problem");
  expect(result.steps.length).toBeLessThanOrEqual(3);
  return result;
}

describe("a healthy session has nothing to diagnose", () => {
  test("quiet when everything is live and known", () => {
    expect(classify({})).toBeNull();
  });

  test("unknown facts are never turned into a problem", () => {
    expect(
      classify({
        savedMac: null,
        discovery: null,
        permissions: null,
        connection: null,
        control: undefined,
      }),
    ).toBeNull();
  });
});

describe("one vector per failure class", () => {
  test("Mac unreachable: the link closed on the network", () => {
    const result = problem({ connection: closed("networkLost") });
    expect(result.kind).toBe("macUnreachable");
    expect(result.title).toBe("Can’t reach this Mac");
    expect(result.action).toBe("retry");
  });

  test("Mac busy: the refusal is named, not a network failure", () => {
    const result = problem({ connection: closed("busy") });
    expect(result.kind).toBe("macBusy");
    expect(result.title).toBe("The Mac is busy.");
    expect(result.detail).toBe("Try again in a little while.");
    expect(result.action).toBe("retry");
  });

  test("Mac unreachable: no route still says it, under `refused`", () => {
    // `refused` is what a missing Home route, a blocked route retry and an
    // offer timeout publish: the Mac has no reachable route.
    const result = problem({ share: { phase: "none" }, connection: closed("refused") });
    expect(result.kind).toBe("macUnreachable");
    expect(result.title).toBe("Can’t reach this Mac");
  });

  test("a deliberate Mac goodbye is not unreachability", () => {
    // Remote Access or internet access was turned off: the Mac answered, and
    // its own close reason is published separately from `refused`.
    const result = classify({
      share: { phase: "none" },
      connection: closed("remoteAccessOff"),
    });
    expect(result).toBeNull();
  });

  test("Mac unreachable: the Mac is locked", () => {
    const result = problem({ connection: closed("macLocked") });
    expect(result.kind).toBe("macUnreachable");
    expect(result.title).toBe("The Mac is locked");
    expect(result.detail).toBe("Unlock the Mac, then try again.");
    expect(result.steps).toEqual([{ label: "The Mac is unlocked", state: "blocked" }]);
  });

  test("Mac unreachable: the Mac has no signed-in session", () => {
    const result = problem({ connection: closed("macSessionUnavailable") });
    expect(result.kind).toBe("macUnreachable");
    expect(result.title).toBe("The Mac isn’t signed in");
    expect(result.steps).toEqual([
      { label: "Your account is active on the Mac", state: "blocked" },
    ]);
  });

  test.each([
    [
      "screenRecording",
      "Allow Screen Recording on your Mac in System Settings › Privacy & Security",
      undefined,
    ],
    [
      "accessibility",
      "Allow Accessibility on your Mac in System Settings › Privacy & Security",
      undefined,
    ],
    ["localNetwork", "Allow Local Network", "openPermissions"],
  ] as const)("permission denied: %s", (name, label, action) => {
    const result = problem({ permissions: { [name]: "denied" } });
    expect(result.kind).toBe("permissionDenied");
    expect(result.title).toBe("Allow access to continue");
    expect(result.steps).toEqual([{ label, state: "blocked" }]);
    expect(result.action).toBe(action);
  });

  test.each(["screenRecording", "accessibility"] as const)("live Mac denial: %s", (name) => {
    const sources = { ...base.sources!, deniedPermission: name };
    expect(problem({ sources, permissions: null }).steps).toEqual(
      problem({ permissions: { [name]: "denied" } }).steps,
    );
    expect(classify({ sources, connection: closed("timeout") })?.kind).toBe("macUnreachable");
  });

  test("Mac permission recovery offers Retry on an ownerless route", () => {
    expect(
      problem({ connection: closed("timeout"), permissions: { screenRecording: "denied" } }).action,
    ).toBe("retry");
  });

  test("permission denied: discovery's own policy denial names Local Network", () => {
    const result = problem({
      discovery: { phase: "policyDenied", names: [], unnamedCount: 0 },
    });
    expect(result.kind).toBe("permissionDenied");
    expect(result.steps).toEqual([{ label: "Allow Local Network", state: "blocked" }]);
    expect(result.action).toBe("openPermissions");
  });

  test("a Mac permission beside this phone's keeps the Settings action", () => {
    const result = problem({
      permissions: { screenRecording: "denied", localNetwork: "denied" },
    });
    expect(result.action).toBe("openPermissions");
    expect(result.steps.map((step) => step.label)).toEqual([
      "Allow Screen Recording on your Mac in System Settings › Privacy & Security",
      "Allow Local Network",
    ]);
  });

  test("window not offered: the shared window closed", () => {
    const result = problem({ share: { phase: "ended", reason: "windowClosed" } });
    expect(result.kind).toBe("windowNotOffered");
    expect(result.title).toBe("No window to share");
    expect(result.action).toBe("openDisplay");
  });

  test("control not granted: the Mac has not answered the ask", () => {
    const result = problem({ control: "pending" });
    expect(result.kind).toBe("controlNotGranted");
    expect(result.title).toBe("Control isn’t allowed");
    expect(result.detail).toBe("Waiting for the Mac to allow control.");
    expect(result.action).toBeUndefined();
  });

  test("control not granted: the Mac does not offer control", () => {
    const result = problem({
      control: "unavailable",
      sources: {
        screen: {
          offered: true,
          displays: [{ id: "d1", name: "Studio Display" }],
          canControl: false,
        },
        window: { offered: false },
      },
    });
    expect(result.kind).toBe("controlNotGranted");
    expect(result.action).toBe("openDisplay");
  });

  test("engine stopped: the native module was replaced", () => {
    const result = problem({ connection: closed("moduleInactive") });
    expect(result.kind).toBe("engineStopped");
    expect(result.title).toBe("Mirroring stopped");
    expect(result.action).toBeUndefined();
  });

  test("engine stopped: backgrounding marks the foreground step blocked", () => {
    const result = problem({ connection: closed("appBackgrounded") });
    expect(result.kind).toBe("engineStopped");
    expect(result.steps[0]).toEqual({
      label: "AppShare is in the foreground",
      state: "blocked",
    });
  });
});

describe("an older Mac host is named, never guessed", () => {
  // No live picture: the state where a stale host actually strands the session.
  const idle: Partial<MirrorProblemInput> = { share: { phase: "none" } };

  test("a stale Mac version asks for a relaunch and names both versions", () => {
    const result = problem({ ...idle, macVersion: "0.6.2", clientVersion: "0.7.0" });
    expect(result.kind).toBe("macOutdated");
    expect(result.title).toBe("Relaunch AppShare on your Mac");
    expect(result.detail).toBe("Your Mac runs AppShare 0.6.2, older than 0.7 on this device.");
    expect(result.action).toBe("retry");
  });

  test("a patch behind is the same protocol line, never stale", () => {
    // The Mac host stays on mac/0.7.0 while its bundle version lags this app:
    // 0.7.4 against 0.7.5 is one protocol line, and the mirror works on it.
    expect(classify({ ...idle, macVersion: "0.7.4", clientVersion: "0.7.5" })).toBeNull();
    expect(classify({ ...idle, macVersion: "0.7", clientVersion: "0.7.5" })).toBeNull();
    expect(classify({ ...idle, macVersion: "0.7.9", clientVersion: "0.7.0" })).toBeNull();
  });

  test("the next protocol line is stale", () => {
    const result = problem({ ...idle, macVersion: "0.7.9", clientVersion: "0.8.0" });
    expect(result.kind).toBe("macOutdated");
  });

  test("a current or newer Mac has no class", () => {
    expect(classify({ ...idle, macVersion: "0.7.0", clientVersion: "0.7.0" })).toBeNull();
    expect(classify({ ...idle, macVersion: "0.7.1", clientVersion: "0.7.0" })).toBeNull();
    // Missing parts compare as zero: v0.7 is 0.7.0.
    expect(classify({ ...idle, macVersion: "v0.7", clientVersion: "0.7.0" })).toBeNull();
    expect(classify({ ...idle, macVersion: "0.10", clientVersion: "0.9" })).toBeNull();
  });

  test("an unknown or unreadable version keeps the generic line", () => {
    expect(classify({ ...idle, macVersion: null, clientVersion: "0.7.0" })).toBeNull();
    expect(classify({ ...idle, macVersion: "0.6.2", clientVersion: null })).toBeNull();
    expect(classify({ ...idle, macVersion: "dev", clientVersion: "0.7.0" })).toBeNull();
    expect(classify({ ...idle, macVersion: "0.6.2", clientVersion: "nightly" })).toBeNull();
  });

  test("a live picture is never interrupted by a version note", () => {
    expect(classify({ macVersion: "0.6.2", clientVersion: "0.7.0" })).toBeNull();
  });
});

describe("precedence when several apply", () => {
  const everythingWrong: Partial<MirrorProblemInput> = {
    connection: closed("moduleInactive"),
    share: { phase: "ended", reason: "windowClosed" },
    control: "pending",
    permissions: { screenRecording: "denied" },
  };

  test("a denied permission outranks an engine stop and every symptom", () => {
    expect(problem(everythingWrong).kind).toBe("permissionDenied");
  });

  test("a denied permission outranks an outdated Mac", () => {
    const result = problem({
      macVersion: "0.6.2",
      clientVersion: "0.7.0",
      permissions: { screenRecording: "denied" },
    });
    expect(result.kind).toBe("permissionDenied");
  });

  test("an outdated Mac outranks a stopped engine", () => {
    const result = problem({
      macVersion: "0.6.2",
      clientVersion: "0.7.0",
      share: { phase: "none" },
      connection: closed("moduleInactive"),
    });
    expect(result.kind).toBe("macOutdated");
  });

  test("a stopped engine outranks an unreachable Mac and its symptoms", () => {
    const result = problem({ ...everythingWrong, permissions: {} });
    expect(result.kind).toBe("engineStopped");
  });

  test("an unreachable Mac outranks window and control", () => {
    const result = problem({
      sources: {
        screen: { offered: false, displays: [], canControl: false },
        window: { offered: false },
        unavailable: "macLocked",
      },
      share: { phase: "ended", reason: "windowClosed" },
      control: "pending",
    });
    expect(result.kind).toBe("macUnreachable");
  });

  test("a window problem outranks a control problem", () => {
    const result = problem({
      share: { phase: "ended", reason: "windowClosed" },
      control: "pending",
    });
    expect(result.kind).toBe("windowNotOffered");
  });
});

describe("the action always names an affordance that can exist", () => {
  const fixtures: ReadonlyArray<readonly [MirrorProblemKind, Partial<MirrorProblemInput>]> = [
    ["permissionDenied", { permissions: { localNetwork: "denied" } }],
    ["macOutdated", { macVersion: "0.6.2", clientVersion: "0.7.0", share: { phase: "none" } }],
    ["macBusy", { connection: closed("busy") }],
    ["macUnreachable", { connection: closed("timeout") }],
    [
      "windowWaiting",
      {
        share: {
          phase: "sharing",
          target: "window",
          app: "Editor",
          title: "Draft",
          picture: { width: 100, height: 100 },
        },
        sources: {
          screen: { offered: false, displays: [], canControl: false },
          window: { offered: false, wait: "minimized" },
        },
      },
    ],
    ["windowNotOffered", { share: { phase: "ended", reason: "windowClosed" } }],
    ["controlNotGranted", { control: "pending" }],
    ["engineStopped", { connection: closed("moduleDestroyed") }],
  ];

  test("maps each class to retry, openPermissions, openDisplay or nothing", () => {
    const actions = Object.fromEntries(
      fixtures.map(([kind, patch]) => [kind, problem(patch).action ?? null]),
    );
    expect(actions).toEqual({
      permissionDenied: "openPermissions",
      macOutdated: "retry",
      macBusy: "retry",
      macUnreachable: "retry",
      windowWaiting: null,
      windowNotOffered: "openDisplay",
      controlNotGranted: null,
      engineStopped: null,
    });
  });
});

describe("the window list names its own state", () => {
  const sharingWindow: ShareState = {
    phase: "sharing",
    target: "window",
    app: "Editor",
    title: "Draft",
    picture: { width: 100, height: 100 },
  };
  const offer = (phase: "available" | "pending" | "ready" | "denied", choices = 0): Sources => ({
    screen: { offered: false, displays: [], canControl: false },
    window: {
      offered: false,
      offer: {
        offerId: "offer-1",
        phase,
        catalog: "running",
        page: 0,
        pageCount: 1,
        choices: Array.from({ length: choices }, (_, index) => ({
          id: `choice-${index}`,
          app: "Editor",
          title: `Draft ${index}`,
          kind: "window" as const,
        })),
      },
    },
  });
  const onWindow: Partial<MirrorProblemInput> = { share: sharingWindow };

  test("a pending offer is a wait, not a problem", () => {
    expect(classify({ ...onWindow, sources: offer("pending") })).toBeNull();
    expect(classify({ ...onWindow, sources: offer("available") })).toBeNull();
  });

  test("a ready offer with windows has nothing to diagnose", () => {
    expect(classify({ ...onWindow, sources: offer("ready", 1) })).toBeNull();
  });

  test("a denial names the refusal, not an empty list", () => {
    const result = problem({ ...onWindow, sources: offer("denied") });
    expect(result.title).toBe("Window sharing isn’t allowed");
    expect(result.detail).toBe("Allow window sharing on the Mac, then try again.");
    expect(result.action).toBe("openDisplay");
  });

  test("a ready empty list names the empty list, not a denial", () => {
    const result = problem({ ...onWindow, sources: offer("ready") });
    expect(result.title).toBe("No windows to share");
    expect(result.detail).toBe("Open a window on the Mac, then try again.");
    expect(result.action).toBe("openDisplay");
  });

  test("a closed window share keeps its own line", () => {
    const result = problem({ share: { phase: "ended", reason: "windowClosed" } });
    expect(result.title).toBe("No window to share");
  });
});

describe("a Windows press is answered in window terms", () => {
  const pressed: Partial<MirrorProblemInput> = {
    share: { phase: "none" },
    windowIntent: true,
    sources: {
      screen: { offered: true, displays: [], canControl: false },
      window: { offered: false },
    },
  };

  test("a Mac publishing no window picker gets the window line, not the screen list", () => {
    const result = problem(pressed);
    expect(result.kind).toBe("windowNotOffered");
    expect(result.title).toBe("No window to share");
    expect(result.detail).toBe("The Mac isn’t offering a window right now.");
    expect(result.action).toBe("openDisplay");
  });

  test("a Windows press with no share yet still gets the window line", () => {
    const result = problem({ ...pressed, share: null });
    expect(result.kind).toBe("windowNotOffered");
    expect(result.title).toBe("No window to share");
  });

  test.each<{ readonly name: string; readonly patch: Partial<MirrorProblemInput> }>([
    { name: "no held publication", patch: { ...pressed, sources: null } },
    {
      name: "a share already starting",
      patch: { ...pressed, share: { phase: "starting", target: "window" } },
    },
    {
      name: "a window list already offered",
      patch: {
        ...pressed,
        sources: {
          ...pressed.sources!,
          window: {
            offered: false,
            offer: {
              offerId: "offer-1",
              phase: "available",
              catalog: "running",
              page: 0,
              pageCount: 1,
              choices: [],
            },
          },
        },
      },
    },
  ])("$name is not turned into a window dead end", ({ patch }) => {
    expect(classify(patch)).toBeNull();
  });

  test("an acknowledged window picker is a wait, not a problem", () => {
    expect(
      classify({
        ...pressed,
        sources: { ...pressed.sources!, window: { offered: false, devicePicker: true } },
      }),
    ).toBeNull();
  });

  test("a Mac offering a window is never called a dead end", () => {
    expect(
      classify({ ...pressed, sources: { ...pressed.sources!, window: { offered: true } } }),
    ).toBeNull();
  });

  test("without the Windows press, the same publication is not a window problem", () => {
    expect(classify({ ...pressed, windowIntent: undefined })).toBeNull();
  });
});

describe("a shared window says why its picture waits", () => {
  const sharingWindow: ShareState = {
    phase: "sharing",
    target: "window",
    app: "Editor",
    title: "Draft",
    picture: { width: 100, height: 100 },
  };
  const waiting = (wait: "minimized" | "otherSpace" | "appHidden"): Sources => ({
    screen: { offered: false, displays: [], canControl: false },
    window: { offered: false, wait },
  });

  test.each([
    ["minimized", "The window is minimized on the Mac."],
    ["otherSpace", "The window is on another Space on the Mac."],
    ["appHidden", "Editor is hidden on the Mac."],
  ] as const)("%s names its own sentence", (wait, title) => {
    const result = problem({ share: sharingWindow, sources: waiting(wait) });
    expect(result.kind).toBe("windowWaiting");
    expect(result.title).toBe(title);
    expect(result.title).not.toBe(wait);
    expect(result.title).not.toContain("otherSpace");
    expect(result.title).not.toContain("appHidden");
    expect(result.detail).toBe("Bring the window back on the Mac to keep mirroring.");
    expect(result.steps).toEqual([]);
    expect(result.action).toBeUndefined();
  });

  test("no wait is no problem", () => {
    const sources: Sources = { ...waiting("minimized"), window: { offered: false } };
    expect(classify({ share: sharingWindow, sources })).toBeNull();
  });

  test("a wait is not read from missing sources", () => {
    expect(classify({ share: sharingWindow, sources: null })).toBeNull();
  });

  test.each([
    ["no share", null],
    ["a share that has not started", { phase: "none" }],
    ["a starting window", { phase: "starting", target: "window" }],
    ["a stopped window", { phase: "ended", reason: "stopped" }],
  ] as const)("a wait speaks only for a live window share: %s", (_name, share) => {
    expect(classify({ share, sources: waiting("minimized") })).toBeNull();
  });

  test("a wait never speaks for a screen share", () => {
    expect(classify({ sources: waiting("minimized") })).toBeNull();
  });

  test("a closed window keeps its own line over a stale wait", () => {
    expect(
      classify({ share: { phase: "ended", reason: "windowClosed" }, sources: waiting("minimized") })
        ?.kind,
    ).toBe("windowNotOffered");
  });

  test("a wait outranks a blocked control line", () => {
    const result = problem({
      share: sharingWindow,
      sources: waiting("minimized"),
      control: "pending",
    });
    expect(result.kind).toBe("windowWaiting");
  });

  test("an unreachable Mac keeps its line over a stale wait", () => {
    const result = problem({
      share: sharingWindow,
      sources: waiting("otherSpace"),
      connection: closed("timeout"),
    });
    expect(result.kind).toBe("macUnreachable");
  });
});

describe("steps stay compact and honest", () => {
  test("three denied permissions are exactly three steps", () => {
    const result = problem({
      permissions: {
        screenRecording: "denied",
        accessibility: "denied",
        localNetwork: "denied",
      },
    });
    expect(result.steps.map((step) => step.label)).toEqual([
      "Allow Screen Recording on your Mac in System Settings › Privacy & Security",
      "Allow Accessibility on your Mac in System Settings › Privacy & Security",
      "Allow Local Network",
    ]);
  });

  test("known saved-Mac and discovery facts become done steps", () => {
    const result = problem({ connection: closed("timeout") });
    expect(result.steps).toEqual([
      { label: "This Mac is saved on this device", state: "done" },
      { label: "Both devices are on one network", state: "done" },
      { label: "The Mac is awake and unlocked", state: "blocked" },
    ]);
  });

  test("an empty discovery names the network, not a wrong Mac state", () => {
    const result = problem({
      connection: closed("networkLost"),
      discovery: { phase: "ready", names: [], unnamedCount: 0 },
    });
    expect(result.detail).toBe("No Mac was found on this network. Check that the Mac is awake.");
  });

  test("a network-saved Mac points at AppShare Network", () => {
    const result = problem({
      connection: closed("timeout"),
      savedMac: { state: "saved", source: "network" },
    });
    expect(result.detail).toBe("Check that both devices are online in AppShare Network.");
  });

  test("a re-pair-required row names pairing before the network", () => {
    const result = problem({
      connection: closed("pairingRequired"),
      savedMac: { state: "re-pair-required", source: "wifi" },
    });
    expect(result.title).toBe("Pair with this Mac again");
    expect(result.detail).toBe("Forget the old pairing on this device, then pair again.");
    expect(result.steps).toEqual([{ label: "The saved pairing is current", state: "blocked" }]);
  });
});
