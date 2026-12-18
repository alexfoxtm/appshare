import { useIsFocused, useNavigation } from "@react-navigation/native";
import type { RouteProp } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from "react";
import { ActivityIndicator, AppState, Platform, View } from "react-native";

import {
  getAppShareMirror,
  isHomeMirrorAvailable,
} from "../../../modules/appshare-mirror/src/index.ts";
import type { RootStackParamList } from "../../Stack";
import { AppText } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { consumeView, type HomeSelection } from "../connection/savedMacs";
import type { MirrorQualityMemory } from "../../lib/mirrorQualityMemory";
import { MirrorStage } from "./MirrorStage";
import {
  captureHeldMirrorSession,
  clearHeldMirrorSession,
  saveHeldMirrorSession,
} from "./mirrorHeldSession";
import { mirrorPresence, retiresMirrorOnAppState } from "./mirrorPresence";
import { recallWindow } from "./mirrorWindowMemory";

function subscribeToAppState(notify: () => void) {
  const subscription = AppState.addEventListener("change", notify);
  return () => subscription.remove();
}

function readAppState() {
  return AppState.currentState;
}

export function MirrorRouteScreen(props: {
  readonly route: RouteProp<RootStackParamList, "Mirror">;
  /**
   * The Mac's remembered display for preselection in the Display card.
   * Selection only: the stage never shares it automatically.
   */
  readonly rememberedDisplayId?: string;
  /** Persist the last successfully shared display for this Mac. */
  readonly onRememberDisplay?: (macId: string, displayId: string) => void;
  /** This device's remembered quality pick per row, shown until the Mac pins one. */
  readonly rememberedQuality?: MirrorQualityMemory;
  /** Persist a confirmed quality pick, or forget it with null (Auto). */
  readonly onRememberQuality?: (
    macId: string,
    row: "maxFPS" | "captureScale",
    value: number | null,
  ) => void;
}) {
  const gt = useGT();
  const navigation = useNavigation();
  const isFocused = useIsFocused();
  const appState = useSyncExternalStore(subscribeToAppState, readAppState);
  const presence = mirrorPresence(appState, isFocused, Platform.OS);
  const leaving = retiresMirrorOnAppState(appState, Platform.OS);
  // An iOS inactive is an interruption, not a blur: the press stays.
  const interrupted = Platform.OS === "ios" && !leaving && appState !== "active";
  const selection = props.route.params?.selection;
  /** This press was admitted by the process Android ended, and is restored from saved state. */
  const resumeFromDeath = props.route.params?.resume === true;
  const claimed = useRef<HomeSelection | null>(null);
  /** The route was retired: a pause delivered after it must not save a hold again. */
  const retired = useRef(false);
  /** The admitted press came back from a background; a new press clears it. */
  const [resumed, setResumed] = useState(false);
  const [admitted, admit] = useState<HomeSelection | null | undefined>(undefined);
  const isRouteActive = useCallback(
    () => mirrorPresence(AppState.currentState, navigation.isFocused(), Platform.OS).interactive,
    [navigation],
  );
  const subscribeToRouteInactive = useCallback(
    (retire: () => void) => {
      const unsubscribe = navigation.addListener("blur", retire);
      const subscription = AppState.addEventListener("change", (state) => {
        // iOS ends on `background`; `inactive` keeps the authorized session.
        if (retiresMirrorOnAppState(state, Platform.OS)) retire();
      });
      // Android's `background` is a pause (split screen, pop-up, the shade).
      // The Activity stop is the real leave, and the native module reports it.
      const stopped =
        Platform.OS === "android"
          ? getAppShareMirror().addListener("onActivityStopped", retire)
          : undefined;
      return () => {
        unsubscribe();
        subscription.remove();
        stopped?.remove();
      };
    },
    [navigation],
  );
  const onClose = () => {
    if (navigation.canGoBack()) navigation.goBack();
    else navigation.navigate("Connections");
  };

  /* oxlint-disable react/set-state-in-effect -- admission follows the app and route lifecycle, which only this effect observes */
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- consume a live press once and retire it even during the capability read
  useLayoutEffect(() => {
    if (!selection || !isFocused) {
      // A route that is not in front, or has no press, forgets it.
      claimed.current = null;
      setResumed(false);
      admit(null);
      return;
    }
    if (leaving) {
      // An iOS background keeps the consumed press for the return to this
      // route: the stage retires but the press stays, shown as the checker.
      admit(undefined);
      return;
    }
    if (interrupted) {
      // An iOS inactive is an interruption, not a blur: keep the stage.
      return;
    }
    // The press was already consumed by an earlier admission: an iOS
    // background retired the stage, and coming back resumes the same press
    // instead of asking for another one. A press restored from saved state
    // was consumed by the process that died, so it resumes the same way.
    if (claimed.current === null && resumeFromDeath) claimed.current = selection;
    const resuming = claimed.current === selection;
    setResumed(resuming);
    if (resuming) {
      admit(selection);
    } else {
      if (!consumeView(selection)) {
        admit(null);
        return;
      }
      claimed.current = selection;
    }
    let alive = true;
    retired.current = false;
    const unsubscribe = subscribeToRouteInactive(() => {
      alive = false;
      retired.current = true;
      // The person left, or the Activity stopped: a held session is over,
      // so a later launch must open the connect screen as usual.
      void clearHeldMirrorSession();
      // A navigation blur forgets the press; an iOS background keeps it.
      if (retiresMirrorOnAppState(AppState.currentState, Platform.OS)) {
        admit(undefined);
      } else {
        claimed.current = null;
        setResumed(false);
        admit(null);
      }
    });
    if (resuming) {
      return () => {
        alive = false;
        unsubscribe();
      };
    }
    void isHomeMirrorAvailable().then((supported) => {
      if (alive) admit(supported && isRouteActive() ? selection : null);
    });
    return () => {
      alive = false;
      unsubscribe();
    };
  }, [
    selection,
    isFocused,
    leaving,
    interrupted,
    isRouteActive,
    subscribeToRouteInactive,
    resumeFromDeath,
  ]);
  /* oxlint-enable react/set-state-in-effect */

  // Android can end a paused process while the Mac still holds the share.
  // Save just enough to return; a real leave clears it above.
  const admittedSelection = admitted === selection ? selection : null;
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the held-session file in step with a paused process Android may end
  useEffect(() => {
    if (Platform.OS !== "android" || admittedSelection === null || appState === "active") return;
    if (retired.current) return;
    const window = recallWindow(admittedSelection.macId);
    const held = captureHeldMirrorSession({
      macId: admittedSelection.macId,
      intent: admittedSelection.intent,
      window:
        window === null
          ? null
          : { choiceId: window.choiceId, app: window.app, title: window.title },
      now: Date.now(),
    });
    if (held !== null) void saveHeldMirrorSession(held);
  }, [admittedSelection, appState]);

  if (!selection || admitted !== selection) {
    return (
      <View className="flex-1 items-center justify-center gap-4 bg-black px-8">
        {admitted === undefined ? (
          <View className="items-center gap-2">
            <ActivityIndicator color="#ffffff" />
            <AppText accessibilityLiveRegion="polite" className="text-center text-sm text-white/70">
              {gt`Checking Mirror availability`}
            </AppText>
          </View>
        ) : (
          <>
            <AppText
              accessibilityLiveRegion="polite"
              accessibilityRole="header"
              className="text-center text-lg font-t3-bold text-white"
            >
              {gt`Mirror isn’t available`}
            </AppText>
            <AppText className="text-center text-sm text-white/70">
              {gt`Open a saved Mac to start mirroring.`}
            </AppText>
          </>
        )}
        <Button label={gt`Back`} icon="chevron.left" tone="secondary" onPress={onClose} />
      </View>
    );
  }

  // A press owns its intent: a replacement for the same Mac and revision
  // must not inherit the previous press's stage state.
  return (
    <MirrorStage
      key={
        selection.macId +
        ":" +
        selection.revision +
        ":" +
        (selection.intent ?? "manual") +
        ":" +
        (selection.press ?? 0)
      }
      macId={selection.macId}
      revision={selection.revision}
      intent={selection.intent}
      resuming={resumed}
      rememberedDisplayId={props.rememberedDisplayId}
      onRememberDisplay={props.onRememberDisplay}
      rememberedQuality={props.rememberedQuality}
      onRememberQuality={props.onRememberQuality}
      active={presence.interactive}
      foreground={presence.foreground}
      isRouteActive={isRouteActive}
      subscribeToRouteInactive={subscribeToRouteInactive}
      onClose={onClose}
    />
  );
}
