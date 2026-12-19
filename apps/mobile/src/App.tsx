import { RegistryContext } from "@effect/atom-react";
import { NavigationContainer, useNavigationContainerRef } from "@react-navigation/native";
import { requireNativeView } from "expo";
import * as SplashScreen from "expo-splash-screen";
import { useState } from "react";
import { StatusBar, type ViewProps } from "react-native";
import { GestureHandlerRootView } from "react-native-gesture-handler";
import { KeyboardProvider } from "react-native-keyboard-controller";
import { SafeAreaProvider } from "react-native-safe-area-context";

import * as Dialog from "./components/ui/Dialog";
import { OverlayPortalHost } from "./components/ui/OverlayPortal";
import {
  AppearancePreferencesProvider,
  installAppearanceRuntime,
  useAppearancePreferences,
} from "./features/settings/appearance/AppearancePreferencesProvider";
import { PairLinkIngress } from "./features/connection/PairLinkIngress";
import { AdaptiveWorkspaceProvider } from "./features/layout/AdaptiveWorkspaceLayout";
import { useIncomingShareIntake } from "./features/sharing/useIncomingShareIntake";
import { HomeTerminalHost } from "./features/terminal/HomeTerminalHost";
import { I18nProvider } from "./i18n/I18nProvider";
import {
  INITIAL_ORIENTATION_STATE,
  encodeOrientationSnapshot,
  resolveOrientation,
} from "./lib/orientationPolicy";
import { useMobileNavigationTheme } from "./lib/useMobileNavigationTheme";
import { NativeLayoutMetricsProvider } from "./native/native-layout-metrics";
import { RootNavigationHost } from "./features/navigation/RootNavigationHost";
import { RootStack, type RootStackParamList } from "./Stack";
import { appAtomRegistry } from "./state/atom-registry";
import "../global.css";

installAppearanceRuntime();

const OrientationOwner = requireNativeView<ViewProps & { snapshot: string }>(
  "T3NativeControls",
  "MirrorOrientation",
);

export default function App() {
  return (
    <RegistryContext.Provider value={appAtomRegistry}>
      <AppearancePreferencesProvider>
        <I18nProvider>
          <AppContent />
        </I18nProvider>
      </AppearancePreferencesProvider>
    </RegistryContext.Provider>
  );
}

function AppContent() {
  const { themeAppearance } = useAppearancePreferences();
  useIncomingShareIntake();
  const navigationTheme = useMobileNavigationTheme();
  const navigation = useNavigationContainerRef<RootStackParamList>();
  const [orientation, setOrientation] = useState(INITIAL_ORIENTATION_STATE);
  const reconcileOrientation = (settled = false) => {
    if (!navigation.isReady()) return;
    const route = navigation.getCurrentRoute();
    const event = { routeName: route?.name, routeKey: route?.key, settled };
    setOrientation((current) => resolveOrientation(current, event).state);
  };

  return (
    <GestureHandlerRootView className="flex-1">
      <KeyboardProvider statusBarTranslucent>
        <SafeAreaProvider>
          <StatusBar barStyle={themeAppearance === "dark" ? "light-content" : "dark-content"} />
          <NativeLayoutMetricsProvider>
            <OrientationOwner
              collapsable={false}
              pointerEvents="none"
              accessible={false}
              style={{ position: "absolute", width: 0, height: 0 }}
              snapshot={encodeOrientationSnapshot({
                revision: orientation.revision,
                key: orientation.heldKey,
              })}
            />
            <AdaptiveWorkspaceProvider>
              {/* First sibling: the Terminal stays attached below every screen. */}
              <HomeTerminalHost />
              <NavigationContainer
                ref={navigation}
                theme={navigationTheme}
                onReady={() => {
                  reconcileOrientation();
                  void SplashScreen.hideAsync().catch(() => {});
                }}
                onStateChange={() => reconcileOrientation()}
              >
                <RootNavigationHost>
                  <RootStack reconcileOrientation={reconcileOrientation} />
                </RootNavigationHost>
              </NavigationContainer>
            </AdaptiveWorkspaceProvider>
            <PairLinkIngress />
          </NativeLayoutMetricsProvider>
          <Dialog.Host />
          <OverlayPortalHost />
        </SafeAreaProvider>
      </KeyboardProvider>
    </GestureHandlerRootView>
  );
}
