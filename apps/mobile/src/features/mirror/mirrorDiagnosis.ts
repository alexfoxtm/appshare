/**
 * The Mirror stage's guided diagnosis: one compact problem model over state the route already
 * holds. It is pure and never probes (no permission check, discovery, request or retry): an
 * unknown fact stays null, a problem is named only when the state proves it, and precedence is
 * permission, outdated host, engine, reachability, window, control.
 */

import { msg } from "gt-react-native";

import { m } from "../../i18n/messages";
import type {
  CloseReason,
  ConnectionState,
  ControlState,
  ShareState,
  Sources,
} from "../../../modules/appshare-mirror/src/index.ts";
import type { HomeDiscoverySnapshot } from "../../connection/homeDiscovery";
import type { Row } from "../../connection/homePairing";
import { rePairRequiredMessage } from "../connection/pairing";
import { describeCloseGuidance, describeCloseReason } from "./mirrorCopy.ts";
import { windowListState, type WindowListState } from "./mirrorOffers.ts";

/** What the caller already knows about one permission; unknown is honest. */
export type MirrorPermissionState = "granted" | "denied" | "unknown";

/**
 * Permission facts, each optional: a surface passes only what it can read
 * without asking the system for anything.
 */
export type MirrorPermissions = {
  readonly screenRecording?: MirrorPermissionState | undefined;
  readonly accessibility?: MirrorPermissionState | undefined;
  readonly localNetwork?: MirrorPermissionState | undefined;
};

/** The saved pairing this route was opened from, when the caller has it. */
export type MirrorSavedMac = Pick<Row, "state" | "source">;

/** The session's control phase, plus the local ask/stop lanes. */
export type MirrorControlState = ControlState | "requesting" | "stopping" | "unavailable";

export type MirrorProblemInput = {
  readonly connection: ConnectionState | null;
  readonly sources: Sources | null;
  readonly share: ShareState | null;
  readonly control: MirrorControlState | undefined;
  readonly savedMac: MirrorSavedMac | null;
  readonly discovery: HomeDiscoverySnapshot | null;
  readonly permissions: MirrorPermissions | null;
  /**
   * The Mac's CFBundleShortVersionString, from the sources payload's
   * `hostVersion`, when the host advertises one.
   */
  readonly macVersion: string | null;
  /** This app's own version, for the same comparison; null when unreadable. */
  readonly clientVersion: string | null;
  /**
   * The route was opened from the Windows tab, so the person asked for one
   * window. A press that has not started a share is still answered in window
   * terms, never with the screen list alone.
   */
  readonly windowIntent?: boolean;
};

export type MirrorProblemStep = {
  readonly label: string;
  readonly state: "done" | "blocked";
};

/** Ids of affordances a host may already have; never a new one. */
export type MirrorProblemAction = "retry" | "openPermissions" | "openDisplay";

export type MirrorProblemKind =
  | "permissionDenied"
  | "macOutdated"
  | "engineStopped"
  | "macBusy"
  | "macUnreachable"
  | "windowWaiting"
  | "windowNotOffered"
  | "controlNotGranted";

export type MirrorProblem = {
  readonly kind: MirrorProblemKind;
  readonly title: string;
  readonly detail: string;
  readonly steps: readonly MirrorProblemStep[];
  readonly action?: MirrorProblemAction | undefined;
};

const ENGINE_STOP_REASONS: ReadonlySet<CloseReason> = new Set([
  "appBackgrounded",
  "moduleInactive",
  "moduleReplaced",
  "moduleDestroyed",
]);

const UNREACHABLE_REASONS: ReadonlySet<CloseReason> = new Set([
  "networkLost",
  "timeout",
  "refused",
  "macSleeping",
  "macRestarting",
  "macQuit",
  "macLocked",
  "macSessionUnavailable",
  "pairingRequired",
  "removed",
]);

type PermissionName = "screenRecording" | "accessibility" | "localNetwork";

const PERMISSION_ORDER: readonly PermissionName[] = [
  "screenRecording",
  "accessibility",
  "localNetwork",
];

/** Whether the permission lives on this phone or on the Mac it connects to. */
function permissionIsLocal(name: PermissionName): boolean {
  return name === "localNetwork";
}

function permissionStepLabel(name: PermissionName): string {
  switch (name) {
    case "screenRecording":
      return m(msg("Allow Screen Recording on your Mac in System Settings › Privacy & Security"));
    case "accessibility":
      return m(msg("Allow Accessibility on your Mac in System Settings › Privacy & Security"));
    case "localNetwork":
      return m(msg("Allow Local Network"));
  }
}

/**
 * Denied permissions in a fixed order. Local Network also follows discovery's
 * own policy denial, which is the platform's answer, not a guess.
 */
function deniedPermissions(input: MirrorProblemInput): PermissionName[] {
  const permissions = input.permissions;
  return PERMISSION_ORDER.filter((name) =>
    name === "localNetwork"
      ? permissions?.localNetwork === "denied" || input.discovery?.phase === "policyDenied"
      : permissions?.[name] === "denied" ||
        (input.connection?.phase === "connected" && input.sources?.deniedPermission === name),
  );
}

function permissionProblem(denied: readonly PermissionName[], retry: boolean): MirrorProblem {
  return {
    kind: "permissionDenied",
    title: m(msg("Allow access to continue")),
    detail: m(msg("Turn on the missing permission for AppShare, then try again.")),
    // One step per denied permission, capped so the card stays compact.
    steps: denied.slice(0, 3).map((name) => ({
      label: permissionStepLabel(name),
      state: "blocked" as const,
    })),
    // Only this phone's permission has a Settings page the app can open; the
    // Mac's are changed on the Mac, which the steps name.
    action: denied.some(permissionIsLocal) ? "openPermissions" : retry ? "retry" : undefined,
  };
}

/**
 * A version as tags and bundles write it ("0.7.0", "v0.7", "0.6.2-beta.1"):
 * the leading digits-and-dots prefix, at most eight parts of at most nine
 * digits each. Trailing zeros are dropped so 0.7 and 0.7.0 are equal, and
 * anything else is no version.
 */
function parseVersion(text: string | null): number[] | null {
  if (text === null) return null;
  let rest = text.trim();
  if (rest.startsWith("v") || rest.startsWith("V")) rest = rest.slice(1);
  const prefix = /^\d+(?:\.\d+)*/.exec(rest)?.[0];
  if (prefix === undefined) return null;
  const parts = prefix.split(".");
  if (parts.length > 8 || parts.some((part) => part.length > 9)) return null;
  const numbers = parts.map(Number);
  while (numbers.at(-1) === 0) numbers.pop();
  return numbers;
}

/** Part by part, a missing part counting as 0: 0.10 > 0.9. */
function compareVersions(a: readonly number[], b: readonly number[]): number {
  for (let index = 0; index < Math.max(a.length, b.length); index++) {
    const left = a[index] ?? 0;
    const right = b[index] ?? 0;
    if (left !== right) return left < right ? -1 : 1;
  }
  return 0;
}

/** At least two parts, trailing zeros already dropped: 1 is "1.0", 0.7 is "0.7". */
function formatVersion(parts: readonly number[]): string {
  const shown = [...parts];
  while (shown.length < 2) shown.push(0);
  return shown.join(".");
}

function outdatedProblem(mac: string, client: string): MirrorProblem {
  return {
    kind: "macOutdated",
    title: m(msg("Relaunch AppShare on your Mac")),
    detail: m(msg`Your Mac runs AppShare ${{ mac }}, older than ${{ client }} on this device.`),
    steps: [
      { label: m(msg("This device runs the newer AppShare")), state: "done" },
      { label: m(msg("Relaunch AppShare on the Mac")), state: "blocked" },
    ],
    action: "retry",
  };
}

/**
 * A version's protocol line: its first two parts, zero-filled. The host's
 * protocol stays mac/0.7.0 while its bundle version can read 0.7.4, so a
 * patch difference never proves the host is too old.
 */
function protocolLine(parts: readonly number[]): number[] {
  return [parts[0] ?? 0, parts[1] ?? 0];
}

/**
 * The normalized versions only when both sides parse and the Mac is strictly
 * older on its protocol line. A missing, unparseable or same-line version is
 * never a guess.
 */
function outdatedVersions(
  input: MirrorProblemInput,
): { mac: string; clientVersion: string } | null {
  const mac = parseVersion(input.macVersion);
  const clientVersion = parseVersion(input.clientVersion);
  if (
    mac === null ||
    clientVersion === null ||
    compareVersions(protocolLine(mac), protocolLine(clientVersion)) >= 0
  )
    return null;
  return { mac: formatVersion(mac), clientVersion: formatVersion(clientVersion) };
}

/**
 * The Mac refused because another device holds it. This is the same refusal
 * copy the close already carries (never a network guess), with no new step:
 * the only way out is for the other device to disconnect or for a retry.
 */
function busyProblem(): MirrorProblem {
  return {
    kind: "macBusy",
    title: describeCloseReason("busy") ?? m(msg("The Mac is busy.")),
    detail: describeCloseGuidance("busy") ?? m(msg("Try again in a little while.")),
    steps: [],
    action: "retry",
  };
}

function engineProblem(closed: Extract<ConnectionState, { phase: "closed" }>): MirrorProblem {
  return {
    kind: "engineStopped",
    title: m(msg("Mirroring stopped")),
    detail: m(msg("Open this Mac again to start a new mirror session.")),
    steps: [
      {
        label: m(msg("AppShare is in the foreground")),
        state: closed.reason === "appBackgrounded" ? "blocked" : "done",
      },
      { label: m(msg("The mirror engine is running")), state: "blocked" },
    ],
  };
}

function unreachableProblem(
  input: MirrorProblemInput,
  closed: Extract<ConnectionState, { phase: "closed" }> | null,
): MirrorProblem {
  const unavailable = input.sources?.unavailable;
  if (unavailable === "macLocked" || closed?.reason === "macLocked") {
    return {
      kind: "macUnreachable",
      title: m(msg("The Mac is locked")),
      detail: m(msg("Unlock the Mac, then try again.")),
      steps: [{ label: m(msg("The Mac is unlocked")), state: "blocked" }],
      action: "retry",
    };
  }
  if (unavailable === "otherUserOnScreen") {
    return {
      kind: "macUnreachable",
      title: m(msg("Someone else is using the Mac")),
      detail: m(msg("Sign in to your account on the Mac, then try again.")),
      steps: [{ label: m(msg("Your account is active on the Mac")), state: "blocked" }],
      action: "retry",
    };
  }
  if (closed?.reason === "macSessionUnavailable") {
    return {
      kind: "macUnreachable",
      title: m(msg("The Mac isn’t signed in")),
      detail: m(msg("Sign in to your account on the Mac, then try again.")),
      steps: [{ label: m(msg("Your account is active on the Mac")), state: "blocked" }],
      action: "retry",
    };
  }
  if (
    closed?.reason === "pairingRequired" ||
    closed?.reason === "removed" ||
    input.savedMac?.state === "re-pair-required"
  ) {
    return {
      kind: "macUnreachable",
      title: m(msg("Pair with this Mac again")),
      detail: m(rePairRequiredMessage),
      steps: [{ label: m(msg("The saved pairing is current")), state: "blocked" }],
      action: "retry",
    };
  }
  const detail =
    closed?.reason === "macSleeping"
      ? m(msg("Wake the Mac, then try again."))
      : closed?.reason === "macRestarting" || closed?.reason === "macQuit"
        ? m(msg("Open AppShare on the Mac, then try again."))
        : closed?.reason === "busy"
          ? m(msg("Close the other Mirror connection, then try again."))
          : input.discovery?.phase === "ready" &&
              input.discovery.names.length + input.discovery.unnamedCount === 0
            ? m(msg("No Mac was found on this network. Check that the Mac is awake."))
            : input.savedMac?.source === "network"
              ? m(msg("Check that both devices are online in AppShare Network."))
              : m(msg("Check that both devices are on the same network."));
  const steps: MirrorProblemStep[] = [];
  if (input.savedMac !== null) {
    steps.push({
      label: m(msg("This Mac is saved on this device")),
      state: input.savedMac.state === "saved" ? "done" : "blocked",
    });
  }
  if (input.discovery !== null) {
    steps.push({
      label: m(msg("Both devices are on one network")),
      state: input.discovery.phase === "ready" ? "done" : "blocked",
    });
  }
  steps.push({ label: m(msg("The Mac is awake and unlocked")), state: "blocked" });
  return {
    kind: "macUnreachable",
    title: m(msg("Can’t reach this Mac")),
    detail,
    steps: steps.slice(0, 3),
    action: "retry",
  };
}

/**
 * The window list's state for the diagnosis, or null when nothing is proved: a pending offer
 * is a wait, a ready nonempty list is healthy, and a denial, an empty list, a lost list or a
 * Mac-ended share are each named. A failed request never reaches the sources publication.
 */
function windowListProblemState(input: MirrorProblemInput): WindowListState | null {
  const shareEnded = input.share?.phase === "ended" ? input.share.reason : null;
  const closed = shareEnded === "windowClosed";
  const target = input.share !== null && "target" in input.share && input.share.target === "window";
  // A Windows press that has not started a share yet is still a window
  // request. A Mac that publishes no window at all - no offered picture, no
  // picker, no list - has nothing for it, so the screen list must not be the
  // only answer. An offered window is never called a dead end.
  const pressed =
    input.windowIntent === true &&
    (input.share === null || input.share.phase === "none") &&
    input.sources !== null &&
    input.sources.window.offered === false &&
    input.sources.window.devicePicker !== true &&
    input.sources.window.offer === undefined;
  if (!target && !closed && !pressed) return null;
  const state = windowListState(input.sources?.window.offer, { closed: closed || pressed });
  return state === "pending" || state === "choices" ? null : state;
}

function windowProblem(input: MirrorProblemInput, state: WindowListState): MirrorProblem {
  const pictureStep: MirrorProblemStep = {
    label: m(msg("The Mac shares a picture")),
    state: input.share?.phase === "sharing" ? "done" : "blocked",
  };
  if (state === "denied") {
    return {
      kind: "windowNotOffered",
      title: m(msg("Window sharing isn’t allowed")),
      detail: m(msg("Allow window sharing on the Mac, then try again.")),
      steps: [pictureStep, { label: m(msg("The Mac allows window sharing")), state: "blocked" }],
      action: "openDisplay",
    };
  }
  if (state === "empty") {
    return {
      kind: "windowNotOffered",
      title: m(msg("No windows to share")),
      detail: m(msg("Open a window on the Mac, then try again.")),
      steps: [pictureStep, { label: m(msg("The Mac offers a window")), state: "blocked" }],
      action: "openDisplay",
    };
  }
  return {
    kind: "windowNotOffered",
    title: m(msg("No window to share")),
    detail: m(msg("The Mac isn’t offering a window right now.")),
    steps: [pictureStep, { label: m(msg("The Mac offers a window")), state: "blocked" }],
    action: "openDisplay",
  };
}

/**
 * The shared window's own wait, or null: the Mac said why its picture
 * stopped moving and the share that wait belongs to is still live. A wait
 * left behind by a finished share never speaks for the next one.
 */
function windowWaitProblem(input: MirrorProblemInput): MirrorProblem | null {
  const wait = input.sources?.window.wait;
  const share = input.share;
  if (wait === undefined || share?.phase !== "sharing" || share.target !== "window") return null;
  return {
    kind: "windowWaiting",
    title:
      wait === "minimized"
        ? m(msg("The window is minimized on the Mac."))
        : wait === "otherSpace"
          ? m(msg("The window is on another Space on the Mac."))
          : m(msg`${{ app: share.app }} is hidden on the Mac.`),
    detail: m(msg("Bring the window back on the Mac to keep mirroring.")),
    steps: [],
  };
}

function isControlBlocked(input: MirrorProblemInput): boolean {
  if (input.share?.phase !== "sharing") return false;
  if (input.control === "pending" || input.control === "requesting") return true;
  if (input.control === "active" || input.control === "available" || input.control === "stopping")
    return false;
  return input.sources?.screen.offered === true && input.sources.screen.canControl === false;
}

function controlProblem(input: MirrorProblemInput): MirrorProblem {
  const pending = input.control === "pending" || input.control === "requesting";
  return {
    kind: "controlNotGranted",
    title: m(msg("Control isn’t allowed")),
    detail: pending
      ? m(msg("Waiting for the Mac to allow control."))
      : m(msg("The Mac isn’t allowing control of this display.")),
    steps: [
      {
        label: m(msg("The picture is live")),
        state: input.share?.phase === "sharing" ? "done" : "blocked",
      },
      { label: m(msg("The Mac allows control")), state: "blocked" },
    ],
    action: pending ? undefined : "openDisplay",
  };
}

/**
 * One problem for the state on screen, or null when nothing is provably wrong.
 * The caller supplies only facts it already holds; this function never reads a
 * permission, starts discovery or contacts the Mac.
 */
export function classifyMirrorProblem(input: MirrorProblemInput): MirrorProblem | null {
  const denied = deniedPermissions(input);
  if (denied.length > 0) {
    return permissionProblem(denied, input.connection?.phase !== "connected");
  }

  // A live picture proves the pair works; an old host is a problem only while
  // the session has nothing to show.
  const livePicture = input.share?.phase === "sharing" || input.share?.phase === "starting";
  if (!livePicture) {
    const outdated = outdatedVersions(input);
    if (outdated !== null) return outdatedProblem(outdated.mac, outdated.clientVersion);
  }

  const connection = input.connection;
  const closed = connection?.phase === "closed" ? connection : null;
  // A retired window link needs the close title and manual Retry, not a live picker.
  if (closed?.reason === "windowClosed") return null;
  if (closed !== null && ENGINE_STOP_REASONS.has(closed.reason)) return engineProblem(closed);
  // A busy Mac is a refusal with its own reason, never a network failure.
  if (closed?.reason === "busy") return busyProblem();

  if (
    input.sources?.unavailable !== undefined ||
    (closed !== null && UNREACHABLE_REASONS.has(closed.reason))
  ) {
    return unreachableProblem(input, closed);
  }

  const windowWait = windowWaitProblem(input);
  if (windowWait !== null) return windowWait;

  const windowState = windowListProblemState(input);
  if (windowState !== null) return windowProblem(input, windowState);
  if (isControlBlocked(input)) return controlProblem(input);
  return null;
}
