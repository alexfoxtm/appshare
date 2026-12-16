import { RegistryContext } from "@effect/atom-react";
import { NavigationContainer } from "@react-navigation/native";
import * as SplashScreen from "expo-splash-screen";
import { StatusBar } from "react-native";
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
import { I18nProvider } from "./i18n/I18nProvider";
import { useMobileNavigationTheme } from "./lib/useMobileNavigationTheme";
import { NativeLayoutMetricsProvider } from "./native/native-layout-metrics";
import { RootStack } from "./Stack";
import { appAtomRegistry } from "./state/atom-registry";
import "../global.css";

installAppearanceRuntime();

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
  const navigationTheme = useMobileNavigationTheme();

  return (
    <GestureHandlerRootView className="flex-1">
      <KeyboardProvider statusBarTranslucent>
        <SafeAreaProvider>
          <StatusBar barStyle={themeAppearance === "dark" ? "light-content" : "dark-content"} />
          <NativeLayoutMetricsProvider>
            <NavigationContainer
              theme={navigationTheme}
              onReady={() => {
                void SplashScreen.hideAsync().catch(() => {});
              }}
            >
              <RootStack />
            </NavigationContainer>
          </NativeLayoutMetricsProvider>
          <Dialog.Host />
          <OverlayPortalHost />
        </SafeAreaProvider>
      </KeyboardProvider>
    </GestureHandlerRootView>
  );
}
