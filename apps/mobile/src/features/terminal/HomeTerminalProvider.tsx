import {
  createContext,
  use,
  useCallback,
  useMemo,
  useState,
  useSyncExternalStore,
  type ReactNode,
} from "react";
import { StyleSheet, View, type NativeSyntheticEvent } from "react-native";

import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import { resolveHomeTerminal, readTerminalStatus, type TerminalStatus } from "./homeTerminalView";
import {
  HomeTerminalRegistry,
  type HomeTerminalNative,
  type HomeTerminalSnapshot,
} from "./homeTerminalRegistry";
import { buildGhosttyThemeConfig, getMobileTerminalTheme } from "./terminalTheme";

const HomeTerminalContext = createContext<HomeTerminalRegistry | null>(null);

export function useHomeTerminalRegistry(): HomeTerminalRegistry {
  const registry = use(HomeTerminalContext);
  if (!registry)
    throw new Error("useHomeTerminalRegistry must be used within HomeTerminalProvider");
  return registry;
}

export function useHomeTerminalSnapshot(): HomeTerminalSnapshot {
  const registry = useHomeTerminalRegistry();
  return useSyncExternalStore(registry.subscribe, registry.getSnapshot);
}

function nativeBridge(bridge: ReturnType<typeof resolveHomeTerminal>): HomeTerminalNative {
  if (!bridge) {
    return {
      available: false,
      reserve: () => false,
      cancel: () => {},
      sendKey: () => Promise.resolve(false),
    };
  }
  const { module } = bridge;
  return {
    available: true,
    reserve: (owner, macId, revision) => module.reserveHomeTerminal(owner, macId, revision),
    cancel: (owner) => module.cancelHomeTerminal(owner),
    sendKey: (owner, sequence, key) => module.sendHomeTerminalKey(owner, sequence, key),
  };
}

/**
 * Keeps the one paired-Mac Terminal above the navigator. The route is a
 * controller: it measures the content rect, reports focus, and ends the
 * session only from the explicit trash. The native view below the navigator
 * stays mounted and visible so a pop or push never tears the PTY down.
 */
export function HomeTerminalProvider({ children }: { readonly children: ReactNode }) {
  const bridge = useMemo(() => resolveHomeTerminal(), []);
  const [registry] = useState(() => new HomeTerminalRegistry(nativeBridge(bridge)));
  const snapshot = useSyncExternalStore(registry.subscribe, registry.getSnapshot);
  const { appearance, themeAppearance, themeId, monoFontFamily } = useAppearancePreferences();
  const fontSize = appearance.terminalFontSize;
  const theme = useMemo(
    () => getMobileTerminalTheme(themeId, themeAppearance),
    [themeId, themeAppearance],
  );
  const terminalStyle = useMemo(
    () => ({
      appearanceScheme: themeAppearance,
      backgroundColor: theme.background,
      foregroundColor: theme.foreground,
      mutedForegroundColor: theme.mutedForeground,
      fontSize,
      fontFamily: monoFontFamily,
      themeConfig: buildGhosttyThemeConfig(theme),
    }),
    [fontSize, monoFontFamily, theme, themeAppearance],
  );
  const onStatus = useCallback(
    (event: NativeSyntheticEvent<TerminalStatus>) => {
      const status = readTerminalStatus(event.nativeEvent);
      if (status) registry.receiveStatus(status);
    },
    [registry],
  );

  const session = snapshot.session;
  const NativeView = bridge?.View;
  const live =
    session !== null && session.reserved && session.rect !== null && NativeView !== undefined
      ? { session, rect: session.rect, NativeView }
      : null;
  return (
    <HomeTerminalContext.Provider value={registry}>
      <View style={styles.root}>
        {live ? (
          <View pointerEvents="box-none" style={StyleSheet.absoluteFill}>
            <View
              pointerEvents="box-none"
              style={{
                position: "absolute",
                left: live.rect.x,
                top: live.rect.y,
                width: live.rect.width,
                height: live.rect.height,
              }}
            >
              <live.NativeView
                key={live.session.owner}
                selection={{
                  macId: live.session.macId,
                  revision: live.session.revision,
                  owner: live.session.owner,
                }}
                terminalStyle={terminalStyle}
                viewerActive={live.session.viewerActive}
                onStatus={onStatus}
                style={styles.terminal}
              />
            </View>
          </View>
        ) : null}
        {children}
      </View>
    </HomeTerminalContext.Provider>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1 },
  terminal: { flex: 1 },
});
