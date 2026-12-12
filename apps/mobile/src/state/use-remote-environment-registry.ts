import * as Dialog from "../components/ui/Dialog";
import { useAtomValue } from "@effect/atom-react";
import { Discovery } from "@t3tools/client-runtime/relay";
import type { EnvironmentId } from "@t3tools/contracts";
import { msg, type Msg } from "gt-react-native";
import { AsyncResult, Atom } from "effect/reactivity";

import { m } from "../i18n/messages";
import { useConnectionController } from "../features/connection/useConnectionController";
import { useAtomCommand } from "./use-atom-command";
import { environmentPresentations } from "./presentation";
import { useWorkspaceConnectionState, useWorkspaceEnvironments } from "./workspace";
import type { SavedRemoteConnection } from "../lib/connection";
import { appAtomRegistry } from "./atom-registry";
import type { ConnectedEnvironmentSummary, EnvironmentRuntimeState } from "./remote-runtime-types";
import { environmentSession } from "./session";
import { environmentCatalog } from "../connection/catalog";
import {
  createRemoteEnvironmentProjectionAtoms,
  createSavedEnvironmentLabelsAtom,
} from "./remote-environment-projections";
import { serverEnvironment } from "./server";
import { relayEnvironmentDiscovery } from "./relay";

const RELAY_REMOVAL_ACCOUNT_NOTE: Record<Discovery.RelayEnvironmentRegistration, string | Msg> = {
  registered: msg`It stays on your ${{ connect: "relay" }} account and keeps its host space. Deregister it under ${{ account: "AppShare account" }} → ${{ connect: "relay" }} to free it.`,
  unregistered: msg`It's no longer on your ${{ connect: "relay" }} account.`,
  unknown: msg`This doesn't change your ${{ connect: "relay" }} account. To deregister it there, use ${{ account: "AppShare account" }} → ${{ connect: "relay" }}.`,
};

const pendingConnectionErrorAtom = Atom.make<string | null>(null).pipe(
  Atom.keepAlive,
  Atom.withLabel("mobile:pending-connection-error"),
);

export function setPendingConnectionError(message: string | null): void {
  appAtomRegistry.set(pendingConnectionErrorAtom, message);
}

const remoteEnvironmentProjections = createRemoteEnvironmentProjectionAtoms({
  presentationAtom: environmentPresentations.presentationAtom,
  preparedConnectionAtom: environmentSession.preparedConnectionValueAtom,
  serverConfigAtom: serverEnvironment.configValueAtom,
});

export const environmentConnectedAtom = Atom.family((environmentId: EnvironmentId) =>
  Atom.make(
    (get) =>
      get(remoteEnvironmentProjections.runtimeStateAtom(environmentId))?.connectionState ===
      "connected",
  ).pipe(Atom.withLabel(`mobile:environment-connected:${environmentId}`)),
);

const EMPTY_SAVED_CONNECTION_ATOM = Atom.make<SavedRemoteConnection | null>(null).pipe(
  Atom.withLabel("mobile:saved-connection:empty"),
);

const EMPTY_RUNTIME_STATE_ATOM = Atom.make<EnvironmentRuntimeState | null>(null).pipe(
  Atom.withLabel("mobile:environment-runtime-state:empty"),
);

export const savedEnvironmentLabelsAtom = createSavedEnvironmentLabelsAtom(
  environmentCatalog.catalogValueAtom,
);

export function useSavedEnvironmentLabels(): ReadonlyMap<EnvironmentId, string> {
  return useAtomValue(savedEnvironmentLabelsAtom);
}

export const savedConnectionsByIdAtom = Atom.make((get) => {
  const catalog = get(environmentCatalog.catalogValueAtom);
  return Object.fromEntries(
    [...catalog.entries.keys()].flatMap((environmentId) => {
      const connection = get(remoteEnvironmentProjections.savedConnectionAtom(environmentId));
      return connection === null ? [] : [[environmentId, connection]];
    }),
  ) as Record<EnvironmentId, SavedRemoteConnection>;
}).pipe(Atom.withLabel("mobile:saved-connections-by-id"));

export function useSavedRemoteConnections() {
  const catalog = useAtomValue(environmentCatalog.catalogValueAtom);
  const savedConnectionsById = useAtomValue(savedConnectionsByIdAtom);

  return {
    isLoadingSavedConnection: !catalog.isReady,
    savedConnectionsById,
  };
}

export function useSavedRemoteConnection(
  environmentId: EnvironmentId | null,
): SavedRemoteConnection | null {
  return useAtomValue(
    environmentId === null
      ? EMPTY_SAVED_CONNECTION_ATOM
      : remoteEnvironmentProjections.savedConnectionAtom(environmentId),
  );
}

export function useRemoteEnvironmentRuntime(
  environmentId: EnvironmentId | null,
): EnvironmentRuntimeState | null {
  return useAtomValue(
    environmentId === null
      ? EMPTY_RUNTIME_STATE_ATOM
      : remoteEnvironmentProjections.runtimeStateAtom(environmentId),
  );
}

export function useRemoteConnectionStatus() {
  const state = useWorkspaceConnectionState();
  const connectedEnvironments: ReadonlyArray<ConnectedEnvironmentSummary> =
    useWorkspaceEnvironments();
  const pendingConnectionError = useAtomValue(pendingConnectionErrorAtom);

  return {
    connectedEnvironments,
    connectionState: state.connectionState,
    connectionError: pendingConnectionError ?? state.connectionError,
  };
}

export function useRemoteConnections(onRemoved: (environmentId: EnvironmentId) => void) {
  const controller = useConnectionController();
  const { connectedEnvironments, connectionError, connectionState } = useRemoteConnectionStatus();

  const retryNow = useAtomCommand(environmentCatalog.retryNow, "environment retry");
  const onReconnectEnvironment = (environmentId: EnvironmentId) => {
    // A press can finish after the row was switched off.
    const current = appAtomRegistry.get(environmentPresentations.presentationAtom(environmentId));
    if (current?.entry.enabled && current.connection.phase !== "unsupported") {
      void retryNow(environmentId);
    }
  };
  const onSetEnvironmentEnabled = (environmentId: EnvironmentId, enabled: boolean) =>
    controller.setEnvironmentEnabled(environmentId, enabled);
  const onSetEnvironmentPinned = (environmentId: EnvironmentId, pinned: boolean) =>
    controller.setEnvironmentPinned(environmentId, pinned);
  const onUpdateEnvironment = (
    environmentId: EnvironmentId,
    updates: { readonly displayUrl: string },
  ) => controller.updateEnvironment(environmentId, updates);

  const onRemoveEnvironmentPress = (environmentId: EnvironmentId) => {
    const environment = connectedEnvironments.find(
      (candidate) => candidate.environmentId === environmentId,
    );
    if (!environment) {
      return;
    }
    const remove = {
      text: m(msg("Remove")),
      style: "destructive",
      onPress: () => {
        void controller.removeEnvironment(environmentId).then((result) => {
          if (AsyncResult.isSuccess(result)) onRemoved(environmentId);
        });
      },
    } as const;
    if (environment.isRelayManaged) {
      const registration = Discovery.relayEnvironmentRegistration(
        appAtomRegistry.get(relayEnvironmentDiscovery.stateValueAtom),
        environmentId,
      );
      const cancel = { text: m(msg("Cancel")), style: "cancel" } as const;
      Dialog.alert(
        m(msg("Remove from this device?")),
        `${m(
          msg`Remove ${{ name: environment.environmentLabel }} from this app and delete its cached threads on this device.`,
        )}\n\n${m(RELAY_REMOVAL_ACCOUNT_NOTE[registration])}`,
        [cancel, remove],
      );
      return;
    }
    Dialog.alert(
      m(msg("Remove from this device?")),
      m(
        msg`Remove ${{ name: environment.environmentLabel }} from this app and delete its cached threads on this device. This doesn't delete anything on the machine it runs on. Switch it off instead to keep it saved.`,
      ),
      [{ text: m(msg("Cancel")), style: "cancel" }, remove],
    );
  };

  return {
    connectionState,
    connectionError,
    connectedEnvironments,
    connectedEnvironmentCount: connectedEnvironments.length,
    onReconnectEnvironment,
    onSetEnvironmentEnabled,
    onSetEnvironmentPinned,
    onUpdateEnvironment,
    onRemoveEnvironmentPress,
  };
}
