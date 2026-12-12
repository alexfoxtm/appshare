import { AppShareConnection, Connection } from "@t3tools/client-runtime/connection";
import { ShellSnapshotLoader } from "@t3tools/client-runtime/state/shell";
import { BoundedThreadSnapshotLoader } from "@t3tools/client-runtime/state/threads";
import { requireOptionalNativeModule } from "expo";
import { Platform } from "react-native";
import * as Layer from "effect/Layer";
import { Atom } from "effect/reactivity";

import type { FoundationHotModule } from "../lib/foundation-fast-refresh";
import { hotSwappableAtomRuntime } from "../lib/hot-swappable-atom-runtime";
import * as Runtime from "../lib/runtime";
import { appAtomRegistry } from "../state/atom-registry";
import { appShareLink } from "./appshare-link";
import * as BackgroundActivity from "./background-activity";
import * as ConnectionPlatform from "./platform";

declare const module: { readonly hot?: FoundationHotModule } | undefined;

/**
 * The AppShare embedded network bridge. Expo resolves this module only in a
 * build that linked it; elsewhere the optional lookup returns null and the
 * seam reports a configuration error instead of opening any upstream socket.
 */
const nativeAppShareNetwork =
  Platform.OS === "ios"
    ? requireOptionalNativeModule<AppShareConnection.AppShareNativeModule>("AppShareNetwork") ?? undefined
    : undefined;
// Expo module functions may rely on their module receiver, so keep it bound.
const nativeGetMacs = nativeAppShareNetwork?.getMacs?.bind(nativeAppShareNetwork);

export const appShareBridge = AppShareConnection.bridgeFromNative(nativeAppShareNetwork);

/** The native pairing screen is offered only when the module exposes it and its switch is on. */
export const isAppSharePairingAvailable = (): boolean =>
  AppShareConnection.pairingAvailable(nativeAppShareNetwork);

const layerAppShare = AppShareConnection.layerFromNative({
  engine: nativeAppShareNetwork,
  link: appShareLink(),
  macs: nativeGetMacs === undefined ? undefined : () => nativeGetMacs(),
});
export { layerAppShare };

const layerProvidedConnectionPlatform = ConnectionPlatform.layer.pipe(Layer.provide(Runtime.layer));

const layerSnapshotLoader = Layer.mergeAll(
  BoundedThreadSnapshotLoader.layer,
  ShellSnapshotLoader.layer,
);

type ConnectionLayerSource =
  | ReturnType<typeof Connection.layerWithAppShare>
  | typeof layerSnapshotLoader
  | typeof Runtime.layer
  | typeof ConnectionPlatform.layer
  | typeof BackgroundActivity.layerObserver
  | typeof BackgroundActivity.layerReporter;

const layerProvidedClientConnection = layerSnapshotLoader.pipe(
  Layer.provideMerge(
    Connection.layerWithAppShare({
      routeOrder: Platform.OS === "android" ? "saved" : "responsive",
      omitKeybindings: true,
      sparseSettings: true,
      usageLimitSources: true,
      hostPressure: true,
      usageLimitsCommand: true,
      providerCatalogsOnDemand: true,
      providerCatalogDigests: true,
      providerStatusDeltas: true,
      modelCapabilityProfiles: true,
      // Halves idle pings. The timeout is checked on ping ticks, after an unanswered ping
      // and 15 s with no frame: within 25 s of the last frame (20 s at the 5 s default),
      // and a host stalled for 10 s can lose the socket (15 s at the default).
      pingInterval: "10 seconds",
    }),
  ),
  Layer.provideMerge(
    Layer.mergeAll(
      Runtime.layer,
      layerProvidedConnectionPlatform,
      BackgroundActivity.layerObserver,
      layerAppShare,
    ),
  ),
);

export const layerConnection = BackgroundActivity.layerReporter.pipe(
  Layer.provideMerge(layerProvidedClientConnection),
);

export const connectionAtomRuntime: Atom.AtomRuntime<
  Layer.Success<ConnectionLayerSource>,
  Layer.Error<ConnectionLayerSource>
> = hotSwappableAtomRuntime({
  id: "t3.mobile.connection-runtime",
  hotModule: typeof module === "undefined" ? undefined : module.hot,
  registry: appAtomRegistry,
  layer: layerConnection,
});
