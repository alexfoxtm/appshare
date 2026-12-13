import { AppShareConnection } from "@t3tools/client-runtime/connection";
import {
  createAtomCommandScheduler,
  createRuntimeCommand,
} from "@t3tools/client-runtime/state/runtime";
import * as Effect from "effect/Effect";
import { Atom } from "effect/reactivity";
import { requireOptionalNativeModule } from "expo";
import { Platform } from "react-native";

/**
 * The AppShare native pairing surface, resolved exactly like the mobile
 * connection runtime: Apple links `AppShareNetwork`; the Android build here
 * does not (expo-module.config.json excludes it), so nothing else is probed.
 */
type NativePairing = AppShareConnection.AppShareNativePairing & {
  cancelPairing(requestId: string): void;
};
const candidate =
  Platform.OS === "ios"
    ? requireOptionalNativeModule<NativePairing>("AppShareNetwork") ??
      undefined
    : undefined;

const nativePairing = typeof candidate?.cancelPairing === "function" ? candidate : undefined;

/** Configuration only: the entry point exists and its switch is on. Never probes the camera. */
export const isAppSharePairingAvailable = (): boolean =>
  AppShareConnection.pairingAvailable(nativePairing);

const PAIRING_UNAVAILABLE = "The AppShare pairing screen is not available in this build.";

/**
 * Pairing on its own: this module never imports the mobile connection runtime
 * or onboarding, so opening the scanner builds no registry, shell or session.
 */
const pairingLayer =
  nativePairing === undefined
    ? AppShareConnection.layerPairingUnavailable(PAIRING_UNAVAILABLE)
    : AppShareConnection.pairingAvailable(nativePairing)
      ? AppShareConnection.layerPairingFromNative(nativePairing)
      : AppShareConnection.layerPairingUnavailable(PAIRING_UNAVAILABLE);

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
      JSON.stringify([input.mountToken, input.anchorTag, input.selectedPeer ?? null, input.requestId]),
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
