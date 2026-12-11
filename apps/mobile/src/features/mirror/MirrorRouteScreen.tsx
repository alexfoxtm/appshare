import { useIsFocused, useNavigation } from "@react-navigation/native";
import type { RouteProp } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import { useCallback, useEffect, useState, useSyncExternalStore } from "react";
import { ActivityIndicator, AppState, View } from "react-native";

import { isHomeMirrorAvailable } from "../../../modules/appshare-mirror/src/index.ts";
import type { RootStackParamList } from "../../Stack";
import { AppText } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { MirrorStage } from "./MirrorStage";

function subscribeToAppState(notify: () => void) {
  const subscription = AppState.addEventListener("change", notify);
  return () => subscription.remove();
}

function appIsActive() {
  return AppState.currentState === "active";
}

export function MirrorRouteScreen(props: {
  readonly route: RouteProp<RootStackParamList, "Mirror">;
}) {
  const gt = useGT();
  const navigation = useNavigation();
  const isFocused = useIsFocused();
  const appActive = useSyncExternalStore(subscribeToAppState, appIsActive);
  const [available, setAvailable] = useState<boolean | null>(null);
  const isRouteActive = useCallback(() => navigation.isFocused() && appIsActive(), [navigation]);
  const subscribeToRouteInactive = useCallback(
    (retire: () => void) => {
      const unsubscribe = navigation.addListener("blur", retire);
      const subscription = AppState.addEventListener("change", (state) => {
        if (state !== "active") retire();
      });
      return () => {
        unsubscribe();
        subscription.remove();
      };
    },
    [navigation],
  );
  const onClose = () => {
    if (navigation.canGoBack()) navigation.goBack();
    else navigation.navigate("Connections");
  };

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- reads the optional native Home Mirror capability
  useEffect(() => {
    let alive = true;
    void isHomeMirrorAvailable().then((supported) => {
      if (alive) setAvailable(supported);
    });
    return () => {
      alive = false;
    };
  }, []);

  if (available !== true) {
    return (
      <View className="flex-1 items-center justify-center gap-4 bg-black px-8">
        {available === null ? (
          <ActivityIndicator
            accessibilityLabel={gt`Checking Mirror availability`}
            color="#ffffff"
          />
        ) : (
          <AppText className="text-center text-sm text-white/70">{gt`Mirror isn’t available`}</AppText>
        )}
        <Button label={gt`Back`} icon="chevron.left" tone="secondary" onPress={onClose} />
      </View>
    );
  }

  return (
    <MirrorStage
      key={props.route.params.macId}
      macId={props.route.params.macId}
      active={isFocused && appActive}
      isRouteActive={isRouteActive}
      subscribeToRouteInactive={subscribeToRouteInactive}
      onClose={onClose}
    />
  );
}
