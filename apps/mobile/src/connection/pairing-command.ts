import { AppShareConnection } from "@t3tools/client-runtime/connection";
import {
  createAtomCommandScheduler,
  createRuntimeCommand,
} from "@t3tools/client-runtime/state/runtime";
import * as Effect from "effect/Effect";
import { Atom } from "effect/reactivity";
import { requireOptionalNativeModule } from "expo";
import { Platform } from "react-native";

import { PairingAnchor } from "./homePairing";

/**
 * The AppShare native pairing surface. Both platforms link `AppShareNetwork`
 * in Home builds; a build without it gets no scanner button. The module is
 * resolved once because Expo links it at build time, but whether its switch is
 * on is asked per call, never cached.
 */
type NativePairing = AppShareConnection.AppShareNativePairing & {
  cancelPairing(requestId: string): void;
};
const candidate =
  Platform.OS === "web"
    ? undefined
    : (requireOptionalNativeModule<NativePairing>("AppShareNetwork") ?? undefined);

const nativePairing =
  typeof candidate?.scanAndPair === "function" && typeof candidate.cancelPairing === "function"
    ? candidate
    : undefined;

/** Configuration only: the entry point exists and its switch is on. Never probes the camera. */
export const isAppSharePairingAvailable = (): boolean =>
  AppShareConnection.pairingAvailable(nativePairing);

/**
 * The one availability answer every entry uses (empty state, Add Mac, the
 * recovery checklist and the compose route). Checked per call: a build without
 * the native half, or with its switch off, shows no scan button.
 */
export const canScanPairingCode = (): boolean =>
  PairingAnchor !== null && isAppSharePairingAvailable();

const PAIRING_UNAVAILABLE = "The AppShare pairing screen is not available in this build.";

/**
 * Pairing on its own: this module never imports the mobile connection runtime
 * or onboarding, so opening the scanner builds no registry, shell or session.
 * The layer is chosen by the module's shape; the service re-checks the switch
 * before each presentation.
 */
const pairingLayer =
  nativePairing === undefined
    ? AppShareConnection.layerPairingUnavailable(PAIRING_UNAVAILABLE)
    : AppShareConnection.layerPairingFromNative(nativePairing);

export const pairingAtomRuntime = Atom.runtime(pairingLayer);

export function cancelNetworkPairing(requestId: string): void {
  try {
    nativePairing?.cancelPairing(requestId);
  } catch {
    // Module teardown independently revokes the presentation.
  }
}

export interface ScanPairingInput {
  readonly requestId: string;
  /** The mounted PairingAnchor's Fabric tag; the sheet never calls this without one. */
  readonly anchorTag: number;
  /** The non-secret token of the mounting sheet; native checks the view carries it. */
  readonly mountToken: string;
  readonly selectedPeer?: string;
  readonly copy?: AppShareConnection.AppSharePairingCopy;
}

export interface ScanPairingSaved {
  readonly status: "saved";
  /** The Mac ID native committed; the public half of `getMacs` rows. */
  readonly macId: string;
}

const pairingScheduler = createAtomCommandScheduler();

export const scanPairing = createRuntimeCommand(pairingAtomRuntime, {
  label: "mobile:connection:scan-pairing",
  scheduler: pairingScheduler,
  concurrency: {
    mode: "singleFlight",
    // One flight per presentation. The token names the mount (and with it
    // the route that owns the sheet), the tag names the Fabric view, and the
    // peer is the chosen Mac. Nothing secret enters the key.
    key: (input: ScanPairingInput) =>
      JSON.stringify([
        input.mountToken,
        input.anchorTag,
        input.selectedPeer ?? null,
        input.requestId,
      ]),
  },
  execute: Effect.fn("MobileConnection.scanPairing")(function* (input: ScanPairingInput) {
    const pairing = yield* AppShareConnection.AppSharePairing;
    const options = {
      requestId: input.requestId,
      anchorTag: input.anchorTag,
      mountToken: input.mountToken,
      ...(input.selectedPeer === undefined ? {} : { selectedPeer: input.selectedPeer }),
      ...(input.copy === undefined ? {} : { copy: input.copy }),
    } satisfies AppShareConnection.AppSharePairingOptions & { requestId: string };
    const paired = yield* pairing.scan(options);
    // Native has already committed the Mac. Project only its public Mac ID:
    // the sheet never learns a key, a peer secret or a registration branch.
    return { status: "saved", macId: paired.appId } satisfies ScanPairingSaved;
  }),
});
