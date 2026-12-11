/** The Mirror route: one Mac's stage, connecting only while the app is
 * active and this route is focused. The saved-Mac entry lives in
 * `ConnectionsRouteScreen`; nothing here adds a bridge, a fallback or a
 * second entry point. */

import { useIsFocused, useNavigation } from "@react-navigation/native";
import type { RouteProp } from "@react-navigation/native";
import { useEffect, useState } from "react";
import { AppState } from "react-native";

import type { RootStackParamList } from "../../Stack";
import { MirrorStage } from "./MirrorStage";

export function MirrorRouteScreen(props: {
  readonly route: RouteProp<RootStackParamList, "Mirror">;
}) {
  const navigation = useNavigation();
  const isFocused = useIsFocused();
  const [appActive, setAppActive] = useState(() => AppState.currentState === "active");

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the route's connect gate in step with the AppState subscription
  useEffect(() => {
    const subscription = AppState.addEventListener("change", (state) => {
      setAppActive(state === "active");
    });
    return () => subscription.remove();
  }, []);

  return (
    <MirrorStage
      key={props.route.params.macId}
      macId={props.route.params.macId}
      active={isFocused && appActive}
      onClose={() => {
        if (navigation.canGoBack()) navigation.goBack();
      }}
    />
  );
}
