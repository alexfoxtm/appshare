import { createNativeStackNavigator } from "@react-navigation/native-stack";
import { Platform } from "react-native";

import { ConnectionsRouteScreen } from "./features/connection/ConnectionsRouteScreen";
import { MirrorRouteScreen } from "./features/mirror/MirrorRouteScreen";
import { SettingsAppShareNetworkRouteScreen } from "./features/settings/appshare-network/SettingsAppShareNetworkRouteScreen";
import { SettingsAppearanceRouteScreen } from "./features/settings/SettingsAppearanceRouteScreen";
import {
  SettingsOpenSourceLicenseRouteScreen,
  SettingsOpenSourceLicensesRouteScreen,
} from "./features/settings/SettingsOpenSourceLicensesRouteScreen";

export type RootStackParamList = {
  Connections: undefined;
  Mirror: { macId: string };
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

export function RootStack() {
  return (
    <Stack.Navigator initialRouteName="Connections" screenOptions={{ headerShown: false }}>
      <Stack.Screen name="Connections" component={ConnectionsRouteScreen} />
      <Stack.Screen
        name="Mirror"
        component={MirrorRouteScreen}
        // The left edge belongs to the Mac's one-finger drags: no system
        // swipe-back here. Leaving still passes the Disconnect confirmation
        // via beforeRemove while the route owns a live session.
        options={{
          orientation: "all",
          gestureEnabled: false,
          ...(Platform.OS === "ios" ? { statusBarStyle: "light" } : {}),
        }}
      />
      <Stack.Screen name="SettingsAppearance" component={SettingsAppearanceRouteScreen} />
      <Stack.Screen
        name="SettingsAppShareNetwork"
        component={SettingsAppShareNetworkRouteScreen}
      />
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
