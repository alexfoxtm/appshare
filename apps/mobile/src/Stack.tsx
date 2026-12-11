import { createNativeStackNavigator } from "@react-navigation/native-stack";

import { ConnectionsRouteScreen } from "./features/connection/ConnectionsRouteScreen";
import { SettingsAppearanceRouteScreen } from "./features/settings/SettingsAppearanceRouteScreen";

export type RootStackParamList = {
  Connections: undefined;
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
      <Stack.Screen name="SettingsAppearance" component={SettingsAppearanceRouteScreen} />
    </Stack.Navigator>
  );
}
