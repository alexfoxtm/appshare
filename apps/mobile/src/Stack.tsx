import { createNativeStackNavigator } from "@react-navigation/native-stack";
import { Platform } from "react-native";

import { ConnectionsRouteScreen } from "./features/connection/ConnectionsRouteScreen";
import type { HomeSelection } from "./features/connection/savedMacs";
import type { TerminalSelection } from "./features/connection/terminalSelection";
import { MirrorRouteScreen } from "./features/mirror/MirrorRouteScreen";
import { HomeTerminalRouteScreen } from "./features/terminal/HomeTerminalRouteScreen";
import { SettingsAppShareNetworkRouteScreen } from "./features/settings/appshare-network/SettingsAppShareNetworkRouteScreen";
import { useAppearancePreferences } from "./features/settings/appearance/AppearancePreferencesProvider";
import { SettingsAppearanceRouteScreen } from "./features/settings/SettingsAppearanceRouteScreen";
import {
  SettingsOpenSourceLicenseRouteScreen,
  SettingsOpenSourceLicensesRouteScreen,
} from "./features/settings/SettingsOpenSourceLicensesRouteScreen";

export type RootStackParamList = {
  Connections: undefined;
  Mirror: { selection: HomeSelection };
  HomeTerminal: { selection: TerminalSelection };
  SettingsAppearance: undefined;
  SettingsAppShareNetwork: undefined;
  SettingsOpenSourceLicenses: undefined;
  SettingsOpenSourceLicense: { entryKey: string };
};

declare global {
  namespace ReactNavigation {
    interface RootParamList extends RootStackParamList {}
  }
}

const Stack = createNativeStackNavigator<RootStackParamList>();

export function RootStack({
  reconcileOrientation,
}: {
  reconcileOrientation: (settled: boolean) => void;
}) {
  const { themeAppearance } = useAppearancePreferences();
  return (
    <Stack.Navigator
      initialRouteName="Connections"
      screenOptions={{ headerShown: false }}
      screenListeners={{
        focus: () => reconcileOrientation(false),
        transitionEnd: () => reconcileOrientation(true),
        gestureCancel: () => reconcileOrientation(true),
      }}
    >
      <Stack.Screen name="Connections" component={ConnectionsRouteScreen} />
      <Stack.Screen
        name="Mirror"
        component={MirrorRouteScreen}
        // The left edge belongs to the Mac's one-finger drags: no system
        // swipe-back here. Leaving still passes the Disconnect confirmation
        // via beforeRemove while the route owns a live session.
        options={{
          ...(Platform.OS === "ios"
            ? { orientation: "all" as const, statusBarStyle: "light" as const }
            : {}),
          gestureEnabled: false,
        }}
      />
      <Stack.Screen
        name="HomeTerminal"
        component={HomeTerminalRouteScreen}
        // The native terminal lives above the navigator and shows through this
        // card, which is why it must never draw an opaque background. The
        // native terminal also owns every gesture; a system swipe-back would
        // pop the controller mid-session.
        options={{
          ...(Platform.OS === "ios"
            ? {
                orientation: "all" as const,
                statusBarStyle: themeAppearance === "dark" ? ("light" as const) : ("dark" as const),
              }
            : {}),
          contentStyle: { backgroundColor: "transparent" },
          gestureEnabled: false,
        }}
      />
      <Stack.Screen name="SettingsAppearance" component={SettingsAppearanceRouteScreen} />
      <Stack.Screen name="SettingsAppShareNetwork" component={SettingsAppShareNetworkRouteScreen} />
      <Stack.Screen
        name="SettingsOpenSourceLicenses"
        component={SettingsOpenSourceLicensesRouteScreen}
      />
      <Stack.Screen
        name="SettingsOpenSourceLicense"
        component={SettingsOpenSourceLicenseRouteScreen}
      />
    </Stack.Navigator>
  );
}
