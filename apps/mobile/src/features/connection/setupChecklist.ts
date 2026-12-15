import type { HomeDiscoverySnapshot } from "../../connection/homeDiscovery";

/**
 * The reachability/setup checklist on the Devices empty or unavailable state.
 *
 * Every step derives ONLY from facts the app already knows: the discovery
 * snapshot another surface is already observing (or null when this screen is
 * not browsing), the existing Local Network permission state, whether Wi-Fi
 * pairing is available in this build, and the already-read saved-Mac list.
 * Nothing here starts discovery, polls, or asks for a permission: discovery
 * stays null on screens that do not browse, and steps simply stay pending
 * until an existing observer reports them.
 */
export type SetupStepState = "done" | "pending" | "blocked";

export type SetupStepId = "macApp" | "network" | "permission" | "savedMac";

export type LocalNetworkAccess = "granted" | "denied" | "unknown";

export type SavedMacsReadState = "ready" | "locked" | "unreadable" | "unavailable";

export interface SetupChecklistFacts {
  /** Null when this screen is not browsing: starting discovery here could
   * prompt for Local Network access, so unknown steps stay pending instead. */
  readonly discovery: HomeDiscoverySnapshot | null;
  /** Existing permission state only; reading it never prompts. */
  readonly localAccess: LocalNetworkAccess;
  /** Whether Wi-Fi pairing is available in this build. */
  readonly pairingAvailable: boolean;
  /** The already-read saved-Mac snapshot, or null before the first read. */
  readonly savedState: SavedMacsReadState | null;
  readonly savedMacCount: number;
  /** Whether a saved Mac uses the AppShare Network path. */
  readonly hasNetworkMac: boolean;
}

export interface SetupStep {
  readonly id: SetupStepId;
  readonly state: SetupStepState;
}

const STEPS: readonly SetupStepId[] = ["macApp", "network", "permission", "savedMac"];

function macAppState(facts: SetupChecklistFacts): SetupStepState {
  const discovery = facts.discovery;
  if (discovery?.phase === "ready") {
    return discovery.names.length > 0 || discovery.unnamedCount > 0 ? "done" : "pending";
  }
  // Nearby discovery is unavailable on this device: this path cannot find the Mac.
  if (discovery?.phase === "unavailable") return "blocked";
  return "pending";
}

function networkState(facts: SetupChecklistFacts): SetupStepState {
  // A saved AppShare Network Mac proves that path reached this device before.
  if (facts.hasNetworkMac) return "done";
  const phase = facts.discovery?.phase;
  // A completed same-network search means the network path works.
  if (phase === "ready") return "done";
  if (phase === "unavailable") return "blocked";
  return "pending";
}

function permissionState(facts: SetupChecklistFacts): SetupStepState {
  if (facts.discovery?.phase === "policyDenied" || facts.localAccess === "denied") return "blocked";
  // A completed search proves browsing worked; an explicit grant speaks for itself.
  if (facts.discovery?.phase === "ready" || facts.localAccess === "granted") return "done";
  return "pending";
}

function savedMacState(facts: SetupChecklistFacts): SetupStepState {
  if (facts.savedState === "ready") {
    return facts.savedMacCount > 0 ? "done" : facts.pairingAvailable ? "pending" : "blocked";
  }
  // Locked, unreadable or not yet read: the list may exist, so never claim blocked.
  return "pending";
}

const DERIVE: Record<SetupStepId, (facts: SetupChecklistFacts) => SetupStepState> = {
  macApp: macAppState,
  network: networkState,
  permission: permissionState,
  savedMac: savedMacState,
};

export function deriveSetupChecklist(facts: SetupChecklistFacts): {
  readonly steps: readonly SetupStep[];
  readonly allReady: boolean;
} {
  const steps = STEPS.map((id) => ({ id, state: DERIVE[id](facts) }));
  return { steps, allReady: steps.every((step) => step.state === "done") };
}
