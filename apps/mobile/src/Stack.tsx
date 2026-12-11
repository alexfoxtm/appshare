import { createNativeStackNavigator } from "@react-navigation/native-stack";

import { ConnectionsRouteScreen } from "./features/connection/ConnectionsRouteScreen";
import { MirrorRouteScreen } from "./features/mirror/MirrorRouteScreen";
import { SettingsAppearanceRouteScreen } from "./features/settings/SettingsAppearanceRouteScreen";

export type RootStackParamList = {
  Connections: undefined;
  Mirror: { macId: string };
  SettingsAppearance: undefined;
};

declare global {
  // eslint-disable-next-line @typescript-eslint/no-namespace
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
        options={{ orientation: "all", gestureEnabled: false }}
      />
      <Stack.Screen name="SettingsAppearance" component={SettingsAppearanceRouteScreen} />
    </Stack.Navigator>
  );
}
