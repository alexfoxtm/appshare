import { useNavigation } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type ReactNode,
} from "react";
import {
  AccessibilityInfo,
  Animated,
  AppState,
  Platform,
  Pressable,
  View,
} from "react-native";
import { Gesture, GestureDetector } from "react-native-gesture-handler";

import { isHomeMirrorAvailable } from "../../../modules/appshare-mirror/src/index.ts";
import { SymbolView } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { confirm } from "../../components/ui/Dialog";
import { ListSection } from "../../components/ui/ListSection";
import { home, type Row, type Snapshot } from "../../connection/homePairing";
import { cn } from "../../lib/cn";
import { beginView } from "./savedMacs";
import { readSavedMacs } from "./savedMacsNative";

const SWIPE_ACTION_WIDTH = 80;
const SWIPE_OPEN_THRESHOLD = SWIPE_ACTION_WIDTH / 2;

function useReduceMotion() {
  const [reduceMotion, setReduceMotion] = useState(false);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- mirror the system motion preference while the section is mounted
  useEffect(() => {
    let mounted = true;
    const subscription = AccessibilityInfo.addEventListener("reduceMotionChanged", (enabled) => {
      if (mounted) setReduceMotion(enabled);
    });
    void AccessibilityInfo.isReduceMotionEnabled().then((enabled) => {
      if (mounted) setReduceMotion(enabled);
    });
    return () => {
      mounted = false;
      subscription.remove();
    };
  }, []);
  return reduceMotion;
}

function SavedMacRow(props: {
  readonly row: Row;
  readonly label: string;
  readonly separated: boolean;
  readonly canView: boolean;
  readonly canRemove: boolean;
  readonly viewable: boolean | null;
  readonly reduceMotion: boolean;
  readonly open: boolean;
  readonly anyOpen: boolean;
  readonly onOpen: () => void;
  readonly onClose: () => void;
  readonly onDismiss: () => void;
  readonly onViewScreen: () => void;
  readonly onViewWindow: () => void;
  readonly onForget: () => void;
}) {
  const gt = useGT();
  const translateX = useRef(new Animated.Value(0)).current;
  const offset = useRef(0);
  const startOffset = useRef(0);
  const swiping = useRef(false);

  const settle = useCallback(
    (value: number) => {
      offset.current = value;
      if (props.reduceMotion) {
        translateX.setValue(value);
        return;
      }
      Animated.spring(translateX, {
        toValue: value,
        useNativeDriver: true,
        speed: 22,
        bounciness: 0,
      }).start();
    },
    [props.reduceMotion, translateX],
  );

  // The parent owns which row is open, so another row closing or a blur can
  // settle this one even when the gesture did not originate here.
  useEffect(() => {
    settle(props.open ? -SWIPE_ACTION_WIDTH : 0);
  }, [props.open, settle]);

  const finishSwipe = () => {
    const shouldOpen = offset.current <= -SWIPE_OPEN_THRESHOLD;
    settle(shouldOpen ? -SWIPE_ACTION_WIDTH : 0);
    // Releasing only reveals the action. It never forgets.
    if (shouldOpen) props.onOpen();
    else props.onClose();
  };

  const pan = Gesture.Pan()
    .enabled(props.canRemove)
    // Horizontal intent only: a vertical drag stays with the scroll view.
    .activeOffsetX([-10, 10])
    .failOffsetY([-10, 10])
    .runOnJS(true)
    .onBegin(() => {
      startOffset.current = offset.current;
      // A new touch clears the last swipe's press guard before the Pressable
      // can see it; the guard then stays set until this touch ends.
      swiping.current = false;
    })
    .onStart(() => {
      // Only a real horizontal drag blocks the row's press. A tap must still
      // reach the Pressable, so this cannot live in onBegin.
      swiping.current = true;
    })
    .onUpdate((event) => {
      const next = Math.min(
        0,
        Math.max(-SWIPE_ACTION_WIDTH, startOffset.current + event.translationX),
      );
      offset.current = next;
      translateX.setValue(next);
    })
    // Runs on release and on cancellation, so an aborted swipe settles instead
    // of leaving the row half open or the press held.
    .onFinalize(() => finishSwipe());

  const pressRow = () => {
    if (swiping.current) return;
    if (props.anyOpen) {
      props.onDismiss();
      return;
    }
    if (props.canView) props.onViewScreen();
  };
  const pressWindow = () => {
    if (swiping.current) return;
    if (props.anyOpen) {
      props.onDismiss();
      return;
    }
    if (props.canView) props.onViewWindow();
  };

  const saved = props.row.state === "saved";
  const status = saved
    ? gt`Saved on this device`
    : props.row.source === "network"
      ? gt`Pair again to view.`
      : gt`Forget the old pairing on this device before pairing again.`;
  const networkNotice =
    props.row.source === "network" ? gt`Manage this Mac in AppShare Network.` : null;
  const unavailableNotice =
    saved && props.viewable === false ? gt`Viewing is unavailable in this build.` : null;
  const rowEnabled = props.canView || props.anyOpen;
  const accessibleName = [
    props.canView ? gt`Start screen mirror` + " · " + props.label : props.label,
    networkNotice,
    unavailableNotice,
  ].filter(Boolean).join(" ");

  return (
    <View
      className={cn(
        "relative bg-grouped-card",
        props.separated && "border-t border-border-subtle",
      )}
    >
      {props.canRemove ? (
        <View style={{ width: SWIPE_ACTION_WIDTH }} className="absolute inset-y-0 right-0">
          <Pressable
            accessibilityElementsHidden={!props.open}
            accessibilityLabel={gt`Forget` + " · " + props.label}
            accessibilityRole="button"
            importantForAccessibility={props.open ? "auto" : "no-hide-descendants"}
            onPress={props.onForget}
            pointerEvents={props.open ? "auto" : "none"}
            className="flex-1 items-center justify-center bg-danger-foreground active:opacity-70"
          >
            <SymbolView name="trash" size={22} tintColorClassName="accent-danger" />
          </Pressable>
        </View>
      ) : null}
      <GestureDetector gesture={pan}>
        <Animated.View style={{ transform: [{ translateX }] }}>
          <View className="flex-row items-center bg-grouped-card">
            <Pressable
              accessibilityActions={
                props.canRemove ? [{ name: "delete", label: gt`Forget` }] : undefined
              }
              accessible
              accessibilityLabel={accessibleName}
              accessibilityValue={{ text: status }}
              accessibilityRole={props.canView ? "button" : "text"}
              accessibilityState={{ disabled: !rowEnabled && !props.canRemove }}
              onAccessibilityAction={(event) => {
                if (props.canRemove && event.nativeEvent.actionName === "delete") props.onForget();
              }}
              onPress={rowEnabled ? pressRow : undefined}
              className="min-h-[72px] min-w-0 flex-1 flex-row items-center gap-3 py-3 pl-4 pr-2 active:bg-subtle"
            >
              <SymbolView
                name="desktopcomputer"
                size={28}
                style={{ flexShrink: 0 }}
                tintColorClassName="accent-foreground"
                type="monochrome"
              />
              <View className="min-w-0 flex-1 gap-0.5">
                <Text numberOfLines={1} className="text-lg font-t3-semibold text-foreground">
                  {props.label}
                </Text>
                <Text numberOfLines={2} className="text-sm text-foreground-muted">
                  {status}
                </Text>
                {networkNotice ? (
                  <Text numberOfLines={2} className="text-sm text-foreground-muted">
                    {networkNotice}
                  </Text>
                ) : null}
                {unavailableNotice ? (
                  <Text numberOfLines={2} className="text-sm text-foreground-muted">
                    {unavailableNotice}
                  </Text>
                ) : null}
              </View>
            </Pressable>
            <Pressable
              accessibilityLabel={gt`Request a window from the Mac` + " · " + props.label}
              accessibilityRole="button"
              accessibilityState={{ disabled: !rowEnabled }}
              disabled={!rowEnabled}
              onPress={pressWindow}
              className="min-h-[48px] min-w-[48px] shrink-0 items-center justify-center active:opacity-60"
            >
              <SymbolView
                name="macwindow"
                size={Platform.OS === "android" ? 24 : 22}
                tintColorClassName="accent-icon-muted"
                type="monochrome"
              />
            </Pressable>
          </View>
        </Animated.View>
      </GestureDetector>
    </View>
  );
}

export function SavedMacMirrorSection({
  refreshVersion,
  emptyAction,
}: {
  readonly refreshVersion?: number;
  readonly emptyAction?: ReactNode;
}) {
  const gt = useGT();
  const navigation = useNavigation();
  const reduceMotion = useReduceMotion();
  const [snapshot, publish] = useState<Snapshot | null>(null);
  const [viewable, setViewable] = useState<boolean | null>(null);
  const [notice, report] = useState("");
  const [openKey, setOpenKey] = useState<string | null>(null);
  const generation = useRef(0);
  const current = useRef<Row[]>([]);
  const confirming = useRef<symbol | null>(null);
  const removing = useRef(false);
  const active = useCallback(
    () => navigation.isFocused() && AppState.currentState === "active", [navigation],
  );

  const invalidate = useCallback(() => {
    generation.current++;
    current.current = [];
    confirming.current = null;
    removing.current = false;
  }, []);

  const refresh = useCallback(() => {
    if (removing.current) return;
    const request = ++generation.current;
    if (!active()) return;
    void readSavedMacs().then((next) => {
      if (request !== generation.current || !active()) return;
      const old = current.current;
      // Discovery also wakes the list. An unchanged read must not cancel a confirmation.
      if (next.status === "ready" && old.length > 0 && next.rows.length === old.length &&
          next.rows.every((row, i) => row.macId === old[i]?.macId &&
            row.revision === old[i]?.revision && row.source === old[i]?.source &&
            row.name === old[i]?.name && row.state === old[i]?.state)) return;
      confirming.current = null;
      current.current = next.status === "ready" ? next.rows : [];
      setOpenKey(null);
      publish(next);
    });
    void isHomeMirrorAvailable().then((enabled) => {
      if (request === generation.current && active()) setViewable(enabled);
    });
  }, [active]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- invalidate held presses immediately, even across batched focus changes
  useLayoutEffect(() => {
    const clear = () => {
      invalidate();
      publish(null);
      report("");
      setViewable(null);
      setOpenKey(null);
    };
    const blur = navigation.addListener("blur", clear);
    const focus = navigation.addListener("focus", refresh);
    const app = AppState.addEventListener("change", (state) => {
      if (state === "active") refresh();
      else clear();
    });
    return () => {
      invalidate();
      app.remove();
      blur();
      focus();
    };
  }, [navigation, invalidate, refresh]);

  useLayoutEffect(refresh, [refresh, refreshVersion]);

  const eligible = (row: Row) => active() && current.current.includes(row) && !confirming.current;

  function forget(row: Row, label: string) {
    if (!eligible(row) || row.source === "network") return;
    const prompt = Symbol();
    confirming.current = prompt;
    confirm({
      title: gt`Forget on this device?`,
      message: label + "\n" + gt`To revoke access on your Mac, remove this device in Settings → Devices.`,
      confirmText: gt`Forget`,
      destructive: true,
      onCancel: () => {
        if (confirming.current === prompt) confirming.current = null;
      },
      onConfirm: async () => {
        if (confirming.current !== prompt || !active() || !current.current.includes(row)) return;
        invalidate();
        removing.current = true;
        publish(null);
        setOpenKey(null);
        const request = generation.current;
        const result = await home.forgetHomeMac(row.macId, row.revision);
        if (request !== generation.current) return;
        removing.current = false;
        if (!active()) return;
        report(result.status === "forgotten" ? gt`Forgotten on this device.` :
          result.status === "stale" ? gt`This pairing changed. Check Saved Macs again.` :
          result.status === "managed-elsewhere" ? gt`Manage this Mac in AppShare Network.` :
          gt`Removal wasn’t confirmed. Check Saved Macs before trying again.`);
        refresh();
      },
    });
  }

  if (!snapshot || snapshot.status === "unavailable") return null;
  const rows = snapshot.status === "ready" ? snapshot.rows : [];
  const ids = rows.map((row) => row.macId).sort();
  return (
    <View className="mt-5 gap-3">
      <ListSection title={gt`Saved Macs`} titleAccessibilityRole="header">
        {notice ? <Text accessibilityLiveRegion="polite" className="px-4 py-2">{notice}</Text> : null}
        {!rows.length ? (
          <Text accessibilityLiveRegion="polite" className="p-4 text-foreground-muted">
            {snapshot.status === "locked" ? gt`Unlock this device to see saved Macs.` :
              snapshot.status === "unreadable" ? gt`Saved Macs couldn’t be read. Try again later.` :
              gt`No Macs saved on this device.`}
          </Text>
        ) : null}
        {rows.map((row, index) => {
          const label = rows.length > 1 ? `${row.name} · ${ids.indexOf(row.macId) + 1}` : row.name;
          const rowKey = row.macId + ":" + row.revision;
          return (
            <SavedMacRow
              key={rowKey}
              row={row}
              label={label}
              separated={index > 0}
              canView={viewable === true && row.state === "saved"}
              canRemove={row.source !== "network"}
              viewable={viewable}
              reduceMotion={reduceMotion}
              open={openKey === rowKey}
              anyOpen={openKey !== null}
              onOpen={() => setOpenKey(rowKey)}
              onClose={() => setOpenKey((key) => (key === rowKey ? null : key))}
              onDismiss={() => setOpenKey(null)}
              onViewScreen={() => {
                if (!eligible(row)) return;
                invalidate();
                navigation.navigate("Mirror", { selection: beginView(row, "screen") });
              }}
              onViewWindow={() => {
                if (!eligible(row)) return;
                invalidate();
                navigation.navigate("Mirror", { selection: beginView(row, "window") });
              }}
              onForget={() => {
                setOpenKey(null);
                forget(row, label);
              }}
            />
          );
        })}
      </ListSection>
      {emptyAction && snapshot.status === "ready" && rows.length === 0 ? emptyAction : null}
    </View>
  );
}
