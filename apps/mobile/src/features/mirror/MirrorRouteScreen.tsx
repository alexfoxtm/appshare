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
import type { MirrorZoomMode } from "./mirrorZoomMode";
import { MirrorStage } from "./MirrorStage";
import {
  MIRROR_BACKGROUND_GRACE_MS,
  mirrorBackgroundSettled,
  mirrorPresence,
  retiresMirrorOnAppState,
  type MirrorRouteInactive,
} from "./mirrorPresence";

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
  /** This Mac's remembered Fit or Fill, applied when the share starts. */
  readonly rememberedZoomMode?: MirrorZoomMode;
  /** Persist a Fit or Fill the person chose. */
  readonly onRememberZoomMode?: (macId: string, mode: MirrorZoomMode) => void;
}) {
  const gt = useGT();
  const navigation = useNavigation();
  const isFocused = useIsFocused();
  const appState = useSyncExternalStore(subscribeToAppState, readAppState);
  const leaving = retiresMirrorOnAppState(appState, Platform.OS);
  /** When the iOS background in progress began; null while in front. */
  const backgroundSince = useRef<number | null>(null);
  /** That background outlived the posture grace: it is a leave. */
  const [backgroundSettled, setBackgroundSettled] = useState(false);
  /** A settled background returned: the stage goes through its leave once. */
  const [resumeEpoch, setResumeEpoch] = useState(0);
  const leavingSettled = leaving && backgroundSettled;
  const presence = mirrorPresence(appState, isFocused, Platform.OS, leaving && !backgroundSettled);
  // An iOS inactive is an interruption, not a blur: the press stays. A
  // background inside the grace is the same interruption: a posture change
  // hands the scene over and can report it for a moment.
  const interrupted = Platform.OS === "ios" && !leavingSettled && appState !== "active";
  const selection = props.route.params?.selection;
  const claimed = useRef<HomeSelection | null>(null);
  /** An Android Activity stop retired the stage; the return re-admits its press. */
  const stopped = useRef(false);
  /** The admitted press came back from a background; a new press clears it. */
  const [resumed, setResumed] = useState(false);
  const [admitted, admit] = useState<HomeSelection | null | undefined>(undefined);
  const isRouteActive = useCallback(
    () => mirrorPresence(AppState.currentState, navigation.isFocused(), Platform.OS).interactive,
    [navigation],
  );
  const subscribeToRouteInactive = useCallback(
    (retire: (reason: MirrorRouteInactive) => void) => {
      const unsubscribe = navigation.addListener("blur", () => retire("blur"));
      // Android's `background` is a pause (split screen, pop-up, the shade).
      // The Activity stop is the real leave, and the native module reports it.
      // iOS background is not an event here: the route settles it after the
      // posture grace, and retiring the stage is that leave's own unmount.
      const stopped =
        Platform.OS === "android"
          ? getAppShareMirror().addListener("onActivityStopped", () => retire("stopped"))
          : undefined;
      return () => {
        unsubscribe();
        stopped?.remove();
      };
    },
    [navigation],
  );
  const onClose = () => {
    if (navigation.canGoBack()) navigation.goBack();
    else navigation.navigate("Connections");
  };

  /* oxlint-disable react/set-state-in-effect -- admission and its background clock follow the app and route lifecycle, which only these effects observe */
  // A posture change can report an iOS background for a moment while the
  // scene is handed over. Only a background that outlives the grace is a
  // leave, so the session, its stream and its input channel are never torn
  // down for a re-layout.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the background clock is the app lifecycle, which only this effect observes
  useEffect(() => {
    if (leaving) {
      if (backgroundSince.current !== null) return;
      backgroundSince.current = Date.now();
      const timer = setTimeout(() => setBackgroundSettled(true), MIRROR_BACKGROUND_GRACE_MS);
      return () => clearTimeout(timer);
    }
    const since = backgroundSince.current;
    backgroundSince.current = null;
    setBackgroundSettled(false);
    // The clock is compared on the way back too: a process frozen past the
    // grace never ran its timer, and that background still left. The new
    // epoch remounts the stage through its ordinary resume path.
    if (!mirrorBackgroundSettled(since, Date.now())) return;
    setResumed(true);
    setResumeEpoch((epoch) => epoch + 1);
  }, [leaving]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- consume a live press once and retire it even during the capability read
  useLayoutEffect(() => {
    if (!selection || !isFocused) {
      // A route that is not in front, or has no press, forgets it.
      claimed.current = null;
      setResumed(false);
      admit(null);
      return;
    }
    if (leavingSettled) {
      // An iOS background keeps the consumed press for the return to this
      // route: the stage retires but the press stays, shown as the checker.
      admit(undefined);
      return;
    }
    if (interrupted) {
      // An iOS inactive, or a background still inside the posture grace, is
      // an interruption, not a blur: keep the stage.
      return;
    }
    // The press was already consumed by an earlier admission: an iOS
    // background retired the stage, and coming back resumes the same press
    // instead of asking for another one.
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
    const unsubscribe = subscribeToRouteInactive((reason) => {
      alive = false;
      // A navigation blur forgets the press. A background keeps it for the
      // return: the stage retires, then the app comes back to the same share.
      // On Android that background is the Activity stop, so the press is kept
      // there too rather than dropped onto the unavailable panel.
      if (reason === "blur") {
        claimed.current = null;
        setResumed(false);
        admit(null);
        return;
      }
      if (reason === "stopped") stopped.current = true;
      admit(undefined);
    });
    if (resuming) {
      return () => {
        alive = false;
        unsubscribe();
      };
    }
    void isHomeMirrorAvailable().then(
      (supported) => {
        if (alive) admit(supported && isRouteActive() ? selection : null);
      },
      (error: unknown) => {
        if (!alive) return;
        console.warn("[mirror] could not check Mirror availability", error);
        // Release the press so a background return cannot re-admit it as a resume.
        claimed.current = null;
        admit(null);
      },
    );
    return () => {
      alive = false;
      unsubscribe();
    };
  }, [selection, isFocused, leavingSettled, interrupted, isRouteActive, subscribeToRouteInactive]);

  // The Android Activity stop is a background AppState never marks as leaving:
  // the press stays claimed, and the return to the foreground admits it again
  // as a resume instead of asking for another one.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the return from a native background re-admits the press it kept
  useLayoutEffect(() => {
    if (!stopped.current || appState !== "active") return;
    stopped.current = false;
    if (!isFocused || claimed.current !== selection) return;
    setResumed(true);
    admit(selection);
  }, [appState, selection, isFocused]);
  /* oxlint-enable react/set-state-in-effect */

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
  // must not inherit the previous press's stage state. The same key names the
  // screen's kept choices, so a recreation restores them and a new press does
  // not inherit them.
  const stageKey =
    selection.macId +
    ":" +
    selection.revision +
    ":" +
    (selection.intent ?? "manual") +
    ":" +
    (selection.press ?? 0) +
    ":" +
    resumeEpoch;
  return (
    <MirrorStage
      key={stageKey}
      screenKey={stageKey}
      macId={selection.macId}
      macName={selection.macName}
      revision={selection.revision}
      intent={selection.intent}
      resuming={resumed}
      rememberedDisplayId={props.rememberedDisplayId}
      onRememberDisplay={props.onRememberDisplay}
      rememberedQuality={props.rememberedQuality}
      onRememberQuality={props.onRememberQuality}
      rememberedZoomMode={props.rememberedZoomMode}
      onRememberZoomMode={props.onRememberZoomMode}
      active={presence.interactive}
      foreground={presence.foreground}
      isRouteActive={isRouteActive}
      subscribeToRouteInactive={subscribeToRouteInactive}
      onClose={onClose}
    />
  );
}
