import { useNavigation, type NavigationProp } from "@react-navigation/native";
import { useState, type ReactNode } from "react";
import { Platform, View } from "react-native";

import type { RootStackParamList } from "../../Stack";
import type { ConnectionsTab } from "../connection/DeviceNavigation";
import { AndroidNavigationScaffold } from "./AndroidNavigationSurface";
import { HomeTabsProvider } from "./HomeTabsContext";
import {
  activeRootDestinationId,
  isHomeTabDestination,
  shouldShowRootNavigation,
  type RootNavigationDestinationId,
} from "./navigationDestinations";
import { useTopRouteName } from "./useTopRouteName";

/**
 * The shared navigation surface around the root stack. Android swaps between
 * the One UI floating pill and the Material bar/rail; every other platform and
 * the full-screen Mirror and Terminal routes keep the stack exactly as it was.
 */
export function RootNavigationHost(props: { readonly children: ReactNode }) {
  const navigation = useNavigation<NavigationProp<RootStackParamList>>();
  const routeName = useTopRouteName();
  const [homeTab, setHomeTab] = useState<ConnectionsTab>("devices");
  const activeId = activeRootDestinationId(routeName, homeTab);
  const visible = Platform.OS === "android" && shouldShowRootNavigation(routeName);

  const select = (id: RootNavigationDestinationId) => {
    if (!isHomeTabDestination(id)) {
      navigation.navigate("SettingsAppearance");
      return;
    }
    setHomeTab(id);
    if (routeName !== "Connections") navigation.navigate("Connections");
  };

  // Compose pairs a Mac: Connections owns the pairing sheet and opens it for
  // the request, whether it was already on screen or the tap brought it back.
  const compose = () => navigation.navigate("Connections", { compose: Date.now() });

  return (
    <HomeTabsProvider tab={homeTab} setTab={setHomeTab}>
      {visible ? (
        <AndroidNavigationScaffold activeId={activeId} onCompose={compose} onSelect={select}>
          {props.children}
        </AndroidNavigationScaffold>
      ) : (
        <View className="flex-1">{props.children}</View>
      )}
    </HomeTabsProvider>
  );
}
