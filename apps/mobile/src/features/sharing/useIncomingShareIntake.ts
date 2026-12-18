import { useEffect, useRef } from "react";
import { AppState } from "react-native";

import { useServerConfigs } from "../../state/entities";
import { receiveIncomingShare } from "./incoming-share-intake";
import type { IncomingShareFileReader } from "./incoming-share-model";

const fileReader: IncomingShareFileReader = {
  readBase64: async (uri) => {
    const { File } = await import("expo-file-system");
    return new File(uri).base64();
  },
  readSize: async (uri) => {
    const { File } = await import("expo-file-system");
    return new File(uri).size ?? null;
  },
  persistFile: async (uri, name) => {
    const { persistComposerAttachmentFile } = await import("../../lib/composerImages");
    return persistComposerAttachmentFile(uri, name);
  },
  // Shared files belong to the sender or the system; this app keeps its own persisted copies only.
  removeOwnedFile: async () => {},
};

/**
 * Receives pending incoming shares at launch and whenever the app returns to the foreground.
 * A refused share shows its reason on screen. Incoming shares stay disabled in the app config, so
 * there is normally nothing pending.
 */
export function useIncomingShareIntake(): void {
  const serverConfig = [...useServerConfigs().values()][0] ?? null;
  const serverConfigRef = useRef(serverConfig);
  serverConfigRef.current = serverConfig;
  const hasServerConfig = serverConfig !== null;
  const busy = useRef(false);

  useEffect(() => {
    const receivePending = async () => {
      if (busy.current) return;
      busy.current = true;
      try {
        const sharing = await import("expo-sharing");
        const payloads = sharing.getSharedPayloads();
        if (payloads.length === 0) return;
        const resolvedPayloads = await sharing.getResolvedSharedPayloadsAsync();
        const result = await receiveIncomingShare({
          payloads,
          resolvedPayloads,
          fileReader,
          id: `share-${Date.now()}`,
          createdAt: new Date().toISOString(),
          serverConfig: serverConfigRef.current,
        });
        // Keep the payloads until the server's limits are known.
        if (result.status !== "pending") sharing.clearSharedPayloads();
      } catch (error) {
        console.warn("[incoming-share] could not receive a share", error);
      } finally {
        busy.current = false;
      }
    };
    void receivePending();
    const subscription = AppState.addEventListener("change", (state) => {
      if (state === "active") void receivePending();
    });
    return () => subscription.remove();
  }, [hasServerConfig]);
}
