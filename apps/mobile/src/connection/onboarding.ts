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
import { connectionAtomRuntime, isAppSharePairingAvailable } from "./runtime";

const onboardingScheduler = createAtomCommandScheduler();

/** Refusal for an AppShare offer. Never points at a scan action that is not offered. */
export const appShareOfferRefusalText = (scanAvailable: boolean): string =>
  scanAvailable
    ? m(msg`Use Scan in AppShare to pair with your Mac.`)
    : m(msg`AppShare pairing links can't be used here. Pair from your Mac instead.`);

/**
 * Refusal for an ordinary address/code. The installed driver connects only
 * through an AppShare identity, which this redemption cannot save, so the copy
 * offers the scan only when it exists.
 */
export const pairingUnavailableText = (scanAvailable: boolean): string =>
  scanAvailable
    ? m(msg`Use Scan in AppShare to pair with your Mac.`)
    : m(msg`Pairing with an address and code isn't available in this build.`);

/**
 * The single-flight key for a pairing URL. The pasted string may carry a
 * one-use secret, so it never appears here: only its classification and the
 * expected machine.
 */
export const connectPairingUrlKey = (input: {
  readonly pairingUrl: string;
  readonly expectedEnvironmentId?: EnvironmentId;
}): string =>
  JSON.stringify([
    AppShareConnection.isRefusedPairingInput(input.pairingUrl)
      ? "<appshare-network-pair>"
      : "<pairing-url>",
    input.expectedEnvironmentId ?? null,
  ]);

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
    key: connectPairingUrlKey,
  },
  execute: Effect.fn("MobileConnection.connectPairingUrl")(function* (input: {
    readonly pairingUrl: string;
    readonly expectedEnvironmentId?: EnvironmentId;
  }) {
    // The layer still provides a pairing service when the presenter is
    // disabled, so availability comes from the capability function, not from
    // the presence of the service. The sheet uses the same one.
    const scanAvailable = isAppSharePairingAvailable();
    if (AppShareConnection.isRefusedPairingInput(input.pairingUrl)) {
      return yield* new ConnectionBlockedError({
        reason: "configuration",
        detail: appShareOfferRefusalText(scanAvailable),
        hop: "device",
      });
    }
    // This mobile graph reaches Macs only through AppShare identity, which an
    // address/code redemption cannot save. Fail before any network or
    // credential use instead of saving a route the driver can never connect.
    return yield* new ConnectionBlockedError({
      reason: "configuration",
      detail: pairingUnavailableText(scanAvailable),
      hop: "device",
    });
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
