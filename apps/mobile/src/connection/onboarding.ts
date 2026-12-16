import {
  AppShareConnection,
  ConnectionBlockedError,
  ConnectionOnboarding,
  EnvironmentRegistry,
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

/** The native scan screen's safe entry point. It returns only the paired envelope or a safe code. */
export interface ScanPairingInput {
  /** The mounted PairingAnchor's Fabric tag; the sheet never calls this without one. */
  readonly anchorTag: number;
  /** The non-secret token of the mounting sheet; native checks the view carries it. */
  readonly mountToken: string;
  readonly selectedPeer?: string;
  readonly copy?: AppShareConnection.AppSharePairingCopy;
  readonly expectedEnvironmentId?: EnvironmentId;
}

export const scanPairing = createRuntimeCommand(connectionAtomRuntime, {
  label: "mobile:connection:scan-pairing",
  scheduler: onboardingScheduler,
  concurrency: {
    mode: "singleFlight",
    // One flight per mount, not per numeric tag: a recycled Fabric tag must
    // never join or inherit an earlier mount's result. Nothing secret enters
    // the key; the token is a non-secret UI handle.
    key: (input: ScanPairingInput) =>
      JSON.stringify([
        input.mountToken,
        input.anchorTag,
        input.selectedPeer ?? null,
        input.expectedEnvironmentId ?? null,
      ]),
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
    // Admission mark, taken before the native screen opens. A Remove while the
    // screen is up advances this environment's mark, so the registration after
    // the scan is refused instead of recreating the removed item. The mark lives
    // with this flight, so the single-flight key and its callers are unchanged.
    const fence = yield* Effect.serviceOption(EnvironmentRegistry.EnvironmentRemovalFence);
    let removalFence: number | undefined;
    if (Option.isSome(fence)) {
      removalFence = yield* fence.value.mark;
    }
    const paired = yield* appShare.value.scan({
      anchorTag: input.anchorTag,
      mountToken: input.mountToken,
      ...(input.selectedPeer === undefined ? {} : { selectedPeer: input.selectedPeer }),
      ...(input.copy === undefined ? {} : { copy: input.copy }),
    });
    return yield* ConnectionOnboarding.registerAppSharePairing(
      paired,
      input.expectedEnvironmentId,
      removalFence,
    );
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
