import {
  AppShareConnection,
  ConnectionBlockedError,
  ConnectionOnboarding,
} from "@t3tools/client-runtime/connection";
import {
  createAtomCommandScheduler,
  createRuntimeCommand,
} from "@t3tools/client-runtime/state/runtime";
import type { EnvironmentId } from "@t3tools/contracts";
import * as Effect from "effect/Effect";
import * as Option from "effect/Option";
import { msg } from "gt-react-native";

import { m } from "../i18n/messages";
import { connectionAtomRuntime } from "./runtime";

const onboardingScheduler = createAtomCommandScheduler();

/**
 * An AppShare offer carries the one-use QR secret. `isNetworkPairInput` is
 * refused before it can reach a pairing dial, a saved profile, a log or an
 * operation key: pairing happens only inside the native scan screen.
 */
const isRefusedAppShareOffer = (pairingUrl: string): boolean =>
  AppShareConnection.isNetworkPairInput(pairingUrl);

/** The native scan screen's safe entry point. It returns only the paired envelope or a safe code. */
export interface ScanPairingInput {
  readonly selectedPeer?: string;
  readonly copy?: AppShareConnection.AppSharePairingCopy;
  readonly expectedEnvironmentId?: EnvironmentId;
}

export const scanPairing = createRuntimeCommand(connectionAtomRuntime, {
  label: "mobile:connection:scan-pairing",
  scheduler: onboardingScheduler,
  concurrency: {
    mode: "singleFlight",
    // The native screen is one presentation at a time; nothing secret enters the key.
    key: (input: ScanPairingInput) =>
      JSON.stringify([input.selectedPeer ?? null, input.expectedEnvironmentId ?? null]),
  },
  execute: Effect.fn("MobileConnection.scanPairing")(function* (input: ScanPairingInput) {
    const appShare = yield* Effect.serviceOption(AppShareConnection.AppSharePairing);
    if (Option.isNone(appShare)) {
      return yield* new ConnectionBlockedError({
        reason: "configuration",
        detail: m(msg`Pairing from a scan is not available in this build.`),
        hop: "device",
      });
    }
    const paired = yield* appShare.value.scan({
      ...(input.selectedPeer === undefined ? {} : { selectedPeer: input.selectedPeer }),
      ...(input.copy === undefined ? {} : { copy: input.copy }),
    });
    return yield* ConnectionOnboarding.registerAppSharePairing(paired, input.expectedEnvironmentId);
  }),
});

export const connectPairingUrl = createRuntimeCommand(connectionAtomRuntime, {
  label: "mobile:connection:connect-pairing-url",
  scheduler: onboardingScheduler,
  concurrency: {
    mode: "singleFlight",
    // The same link used for another machine needs its own expected-machine check.
    // A refused AppShare offer never becomes a key: its secret stays out of it.
    key: (input: { readonly pairingUrl: string; readonly expectedEnvironmentId?: EnvironmentId }) =>
      JSON.stringify([
        isRefusedAppShareOffer(input.pairingUrl) ? "<appshare-network-pair>" : input.pairingUrl,
        input.expectedEnvironmentId ?? null,
      ]),
  },
  execute: Effect.fn("MobileConnection.connectPairingUrl")(function* (input: {
    readonly pairingUrl: string;
    readonly expectedEnvironmentId?: EnvironmentId;
  }) {
    if (isRefusedAppShareOffer(input.pairingUrl)) {
      return yield* new ConnectionBlockedError({
        reason: "configuration",
        detail: m(msg`Use Scan in AppShare to pair with your Mac.`),
        hop: "device",
      });
    }
    // The ordinary T3 address/code flow, unchanged. AppShare Macs pair from
    // the native scan screen, never from a URL through this dial.
    const onboarding = yield* ConnectionOnboarding.ConnectionOnboarding;
    return yield* onboarding.registerPairing(input);
  }),
});

export const updateBearerConnection = createRuntimeCommand(connectionAtomRuntime, {
  label: "mobile:connection:update-bearer",
  scheduler: onboardingScheduler,
  concurrency: {
    mode: "serial",
    key: (input: { readonly environmentId: EnvironmentId }) => input.environmentId,
  },
  execute: (input: { readonly environmentId: EnvironmentId; readonly httpBaseUrl: string }) =>
    ConnectionOnboarding.ConnectionOnboarding.pipe(
      Effect.flatMap((onboarding) => onboarding.updateBearer(input)),
    ),
});

export const reachesEnvironment = createRuntimeCommand(connectionAtomRuntime, {
  label: "mobile:connection:reaches-environment",
  execute: (input: { readonly host: string; readonly environmentId: EnvironmentId }) =>
    ConnectionOnboarding.ConnectionOnboarding.pipe(
      Effect.flatMap((onboarding) => onboarding.reaches(input)),
    ),
});

export const pairRouteDirectly = createRuntimeCommand(connectionAtomRuntime, {
  label: "mobile:connection:pair-route-directly",
  scheduler: onboardingScheduler,
  concurrency: {
    mode: "singleFlight",
    key: (input: ConnectionOnboarding.DirectPairingInput) => input.routeId,
  },
  execute: (input: ConnectionOnboarding.DirectPairingInput) =>
    ConnectionOnboarding.ConnectionOnboarding.pipe(
      Effect.flatMap((onboarding) => onboarding.pairDirectly(input)),
    ),
});
