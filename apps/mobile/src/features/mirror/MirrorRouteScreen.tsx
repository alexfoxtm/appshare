/**
 * The Mirror route screen: mounts the stage for one Mac.
 *
 * No entry point lives here on purpose — the connected-row → Mirror wiring
 * stays with the integration lane (it owns `ConnectionsRouteScreen`). This
 * route only reads `route.params.macId` and hands control to `MirrorStage`,
 * so the viewer adds no sign-in, network or bridge behaviour of its own.
 */

import type { RouteProp } from "@react-navigation/native";
import { useNavigation } from "@react-navigation/native";

import type { RootStackParamList } from "../../Stack";
import { MirrorStage } from "./MirrorStage";

export function MirrorRouteScreen(props: { readonly route: RouteProp<RootStackParamList, "Mirror"> }) {
  const navigation = useNavigation();
  return (
    <MirrorStage
      macId={props.route.params.macId}
      onClose={() => {
        if (navigation.canGoBack()) navigation.goBack();
      }}
    />
  );
}
