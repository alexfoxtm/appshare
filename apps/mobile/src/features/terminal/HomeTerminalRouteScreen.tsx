import { useIsFocused, useNavigation } from "@react-navigation/native";
import type { NavigationProp, RouteProp } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import { useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import {
  ActivityIndicator,
  AppState,
  Pressable,
  Platform,
  StyleSheet,
  View,
  type NativeSyntheticEvent,
} from "react-native";
import { useKeyboardState } from "react-native-keyboard-controller";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import type { RootStackParamList } from "../../Stack";
import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { useToolbarLayout } from "../../components/ui/useToolbarLayout";
import { Menu } from "../../components/ui/Menu";
import {
  findAppBarMenuItem,
  menuActionsFromAppBarItems,
} from "../../components/ui/menuActionItems";
import { ScreenContent } from "../../components/ui/ScreenContent";
import { IconButton } from "../../components/ui/IconButton";
import { stepTerminalFontSize } from "../../lib/appearancePreferences";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import { TerminalSurface } from "./NativeTerminalSurface";
import {
  TerminalAccessory,
  TERMINAL_ACCESSORY_HEIGHT,
  type TerminalToolbarAction,
  useTerminalFontMenu,
} from "./TerminalAccessory";
import { getMobileTerminalTheme } from "./terminalTheme";
import { useTerminalKeepAwake } from "./terminalKeepAwake";
import type { PendingModifier } from "./terminalInput";
import { consumeTerminal, type TerminalSelection } from "../connection/terminalSelection";
import {
  readTerminalStatus,
  resolveHomeTerminal,
  type TerminalKey,
  type TerminalPhase,
  type TerminalStatus,
} from "./homeTerminalView";

function createTerminalActivity() {
  // Android can blur the window while AppState still reports "active".
  let windowFocused = true;
  const listeners = new Set<() => void>();
  const notify = () => {
    for (const listener of listeners) listener();
  };
  return {
    current: () => AppState.currentState === "active" && windowFocused,
    notify,
    setWindowFocused(focused: boolean) {
      windowFocused = focused;
      notify();
    },
    subscribe(listener: () => void) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
  };
}

// Native phases only move forward. A late event can neither restart a finished
// owner nor put a waiting surface back over an opened one.
const PHASE_RANK: Readonly<Record<TerminalPhase, number>> = {
  connecting: 0,
  waiting: 1,
  opening: 2,
  ready: 3,
  ended: 4,
  unavailable: 4,
  closed: 4,
  failed: 4,
};

function isLivePhase(phase: TerminalPhase) {
  return PHASE_RANK[phase] < PHASE_RANK.ended;
}

type SessionState =
  | { readonly kind: "idle" }
  | {
      readonly kind: "live";
      readonly selection: TerminalSelection;
      readonly phase: TerminalPhase;
    }
  | { readonly kind: "rejected" }
  | { readonly kind: "retired" };

export function HomeTerminalRouteScreen({
  route,
}: {
  readonly route: RouteProp<RootStackParamList, "HomeTerminal">;
}) {
  const selection = route.params?.selection;
  // Native toolbar callbacks are positional. A copied route must not inherit
  // the previous selection's toolbar, even if the owner string is identical.
  const [visit, setVisit] = useState({ selection, index: 0 });
  if (visit.selection !== selection) {
    setVisit({ selection, index: visit.index + 1 });
    return null;
  }
  return (
    <HomeTerminalSession
      key={`${route.key}:${visit.index}`}
      routeKey={route.key}
      selection={selection}
    />
  );
}

function TerminalBarButton(props: {
  label: string;
  icon: AppSymbolName;
  disabled?: boolean;
  onPress: () => void;
}) {
  return (
    <Pressable
      accessibilityLabel={props.label}
      accessibilityRole="button"
      accessibilityState={{ disabled: !!props.disabled }}
      disabled={props.disabled}
      onPress={props.onPress}
      style={({ pressed }) => ({
        width: 48,
        height: 48,
        alignItems: "center",
        justifyContent: "center",
        opacity: props.disabled ? 0.36 : pressed ? 0.58 : 1,
      })}
    >
      <SymbolView name={props.icon} size={24} tintColorClassName="accent-foreground" />
    </Pressable>
  );
}

// Keep the actual press targets inside the keyed visit. Native stack items
// route old presses by toolbar position after a route's params are replaced.
function TerminalHeader(props: {
  ready: boolean;
  label: string;
  close: () => void;
  fontMenu: ReturnType<typeof useTerminalFontMenu>;
}) {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const layout = useToolbarLayout();
  return (
    <View
      style={{
        flexDirection: "row",
        alignItems: "center",
        paddingLeft: insets.left + 4,
        paddingRight: insets.right + 4,
        paddingTop: layout.paddingTop,
        paddingBottom: layout.paddingBottom,
        minHeight: layout.height + layout.paddingTop + layout.paddingBottom,
      }}
    >
      <TerminalBarButton
        label={gt`Back`}
        icon={Platform.OS === "ios" ? "chevron.left" : "arrow.left"}
        onPress={props.close}
      />
      <AppText
        accessibilityRole="header"
        className="min-w-0 flex-1 text-lg font-t3-medium"
        numberOfLines={1}
      >
        {gt({ context: "screen title" })`Terminal`}
      </AppText>
      {props.ready && Platform.OS === "ios" && "items" in props.fontMenu ? (
        <Menu
          accessibilityRole="button"
          accessibilityLabel={gt`Terminal options`}
          accessible
          actions={menuActionsFromAppBarItems(props.fontMenu.items)}
          onPressAction={({ nativeEvent }) => {
            const item = findAppBarMenuItem([props.fontMenu], nativeEvent.event);
            if (item && !item.disabled) item.onPress();
          }}
        >
          <View
            pointerEvents="none"
            style={{ width: 48, height: 48, alignItems: "center", justifyContent: "center" }}
          >
            <SymbolView name="terminal" size={24} tintColorClassName="accent-foreground" />
          </View>
        </Menu>
      ) : props.ready && "items" in props.fontMenu ? (
        props.fontMenu.items.map((item) =>
          "onPress" in item ? (
            <TerminalBarButton
              key={item.id}
              icon={
                item.id === "font-decrease" ? "textformat.size.smaller" : "textformat.size.larger"
              }
              label={item.title}
              onPress={item.onPress}
              disabled={item.disabled}
            />
          ) : null,
        )
      ) : null}
      <TerminalBarButton
        label={props.label}
        icon={props.ready ? "trash" : "xmark"}
        onPress={props.close}
      />
    </View>
  );
}

type TerminalActions = {
  selection: TerminalSelection | undefined;
  close(): void;
  sendKey(key: TerminalKey): void;
  status(status: TerminalStatus): void;
};

function HomeTerminalSession({
  routeKey,
  selection,
}: {
  readonly routeKey: string;
  readonly selection: TerminalSelection | undefined;
}) {
  const gt = useGT();
  const navigation = useNavigation<NavigationProp<RootStackParamList>>();
  const isFocused = useIsFocused();
  const insets = useSafeAreaInsets();
  const [activity] = useState(createTerminalActivity);
  const appActive = useSyncExternalStore(activity.subscribe, activity.current);
  const active = isFocused && appActive;
  const keyboardVisible = useKeyboardState((state) => state.isVisible);
  const keyboardHeight = useKeyboardState((state) => state.height);
  const [requestedKeys, setRequestedKeys] = useState(false);
  // A hardware keyboard can focus the terminal without showing an IME.
  if (requestedKeys && keyboardVisible) setRequestedKeys(false);
  const { appearance, themeAppearance, themeId, setTerminalFontSize } = useAppearancePreferences();
  const fontSize = appearance.terminalFontSize;
  const theme = useMemo(
    () => getMobileTerminalTheme(themeId, themeAppearance),
    [themeId, themeAppearance],
  );
  const fontMenu = useTerminalFontMenu({
    fontSize,
    onDecreaseFontSize: () => setTerminalFontSize(stepTerminalFontSize(fontSize, -1)),
    onIncreaseFontSize: () => setTerminalFontSize(stepTerminalFontSize(fontSize, 1)),
  });
  const [modifier, setModifier] = useState<PendingModifier | null>(null);
  const bridge = useMemo(resolveHomeTerminal, []);
  const hasInputPresentation =
    typeof bridge?.module.sendHomeTerminalKeyForPresentation === "function";
  const [inputState, setInputState] = useState<TerminalStatus["input"]>();
  const [minimumInputGeneration, setMinimumInputGeneration] = useState(1);
  const NativeView = bridge?.View;
  const [state, setState] = useState<SessionState>({ kind: "idle" });
  const claim = useRef<TerminalSelection | null>(null);
  const actions = useRef<TerminalActions | null>(null);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- owns the native attachment across navigation and app events
  useLayoutEffect(() => {
    let mounted = true;
    let stopped = false;
    let reserved = false;
    let closing = false;
    let phase: TerminalPhase = "connecting";
    let sequence = 0;
    let drainOwner: object | null = null;
    let input: TerminalStatus["input"];
    let minimumGeneration = 1;
    let focusRead: object | null = null;
    const queue: TerminalKey[] = [];

    function ownsRoute() {
      if (!mounted || !navigation.isFocused()) return false;
      const stack = navigation.getState();
      const top = stack.routes[stack.index];
      const selected = top?.params && "selection" in top.params ? top.params.selection : undefined;
      return top?.key === routeKey && top.name === "HomeTerminal" && selected === selection;
    }

    function maySend() {
      return (
        ownsRoute() &&
        activity.current() &&
        (!hasInputPresentation ||
          (input?.state === "active" && input.generation >= minimumGeneration))
      );
    }

    function discardInput() {
      drainOwner = null;
      queue.length = 0;
      if (mounted) {
        setRequestedKeys(false);
        setModifier(null);
      }
    }

    function finish(next: SessionState = { kind: "retired" }) {
      if (stopped) return;
      stopped = true;
      claim.current = null;
      discardInput();
      if (reserved && selection) {
        reserved = false;
        try {
          bridge?.module.cancelHomeTerminal(selection.owner);
        } catch {
          // Native module invalidation independently tears down its attachment.
        }
      }
      if (mounted) setState(next);
    }

    function close() {
      if (closing || !ownsRoute()) return;
      closing = true;
      try {
        finish();
        if (!ownsRoute()) return;
        if (navigation.canGoBack()) navigation.goBack();
        else navigation.navigate("Connections");
      } finally {
        closing = false;
      }
    }

    function status(value: TerminalStatus) {
      if (stopped || !reserved || !selection || value.owner !== selection.owner) return;
      if (!ownsRoute()) return finish();
      if (value.input !== undefined) {
        if (input !== undefined) {
          if (
            value.input.generation < input.generation ||
            (value.input.generation === input.generation && value.input.state !== input.state)
          )
            return;
        }
        if (value.input.generation !== input?.generation) {
          discardInput();
          input = value.input;
          setInputState(input);
        }
      }
      if (value.phase === "ready" && value.modifier !== undefined) {
        if (maySend()) setModifier(value.modifier === "none" ? null : value.modifier);
      }
      if (PHASE_RANK[value.phase] <= PHASE_RANK[phase]) return;
      phase = value.phase;
      const next: SessionState = { kind: "live", selection, phase };
      if (isLivePhase(phase)) setState(next);
      else finish(next);
    }

    async function drain() {
      if (drainOwner !== null || !selection || !bridge) return;
      const attempt = {};
      drainOwner = attempt;
      try {
        while (
          drainOwner === attempt &&
          queue.length &&
          !stopped &&
          phase === "ready" &&
          reserved
        ) {
          if (!maySend()) return discardInput();
          const key = queue.shift();
          if (!key) return;
          const scoped = bridge.module.sendHomeTerminalKeyForPresentation;
          const accepted = await (typeof scoped === "function"
            ? input?.state === "active" &&
              scoped.call(bridge.module, selection.owner, ++sequence, key, input.generation)
            : bridge.module.sendHomeTerminalKey(selection.owner, ++sequence, key));
          if (drainOwner !== attempt || !maySend()) return;
          if (!accepted) {
            // Native may have just suspended before its status reached JS.
            // User input is not a lifetime signal for an opened attachment.
            if (typeof scoped === "function") return discardInput();
            finish({ kind: "live", selection, phase: "failed" });
            return;
          }
        }
      } catch {
        if (drainOwner !== attempt || !maySend()) return;
        if (hasInputPresentation) discardInput();
        else finish({ kind: "live", selection, phase: "failed" });
      } finally {
        if (drainOwner === attempt) drainOwner = null;
      }
    }

    function sendKey(key: TerminalKey) {
      if (!maySend() || stopped || !reserved || phase !== "ready" || queue.length >= 32) return;
      queue.push(key);
      void drain();
    }

    // Only an explicit exit retires an opened owner: another screen, a back
    // gesture or a replaced selection. A short foreground loss keeps it and
    // native suspends and revalidates it. Anything not opened has nothing to
    // preserve, so a background retires it, exactly as native does.
    const retire = () => finish();
    const removeBlur = navigation.addListener("blur", retire);
    const removeBack = navigation.addListener("beforeRemove", retire);
    function loseInput() {
      focusRead = null;
      discardInput();
      if (hasInputPresentation && input?.state === "active") {
        // JS focus returning is not a native resume. The prior presentation
        // is stale even when the native suspend event is still queued.
        minimumGeneration = Math.max(minimumGeneration, input.generation + 1);
        setMinimumInputGeneration(minimumGeneration);
      }
      if (phase !== "ready") retire();
    }
    function reconcileFocus() {
      const read = bridge?.module.currentHomeTerminalInputPresentation;
      if (
        !hasInputPresentation ||
        !bridge ||
        !selection ||
        typeof read !== "function" ||
        stopped ||
        phase !== "ready" ||
        !ownsRoute() ||
        !activity.current() ||
        maySend()
      )
        return;
      const attempt = {};
      focusRead = attempt;
      // A resumed native event can precede RN's delayed blur. Only a new
      // read of the exact native view's real focus may settle that ordering.
      void Promise.resolve()
        .then(() => read.call(bridge.module, selection.owner))
        .then((raw) => {
          if (focusRead !== attempt || stopped || !ownsRoute() || !activity.current()) return;
          const current = readTerminalStatus(raw);
          if (
            current?.owner !== selection.owner ||
            current.phase !== "ready" ||
            current.input?.state !== "active" ||
            (input !== undefined &&
              (current.input.generation < input.generation ||
                (current.input.generation === input.generation && input.state === "suspended")))
          )
            return;
          minimumGeneration = current.input.generation;
          setMinimumInputGeneration(minimumGeneration);
          status(current);
        })
        .catch(() => {
          // An unavailable read cannot certify input. Wait for native status.
        });
    }
    const change = AppState.addEventListener("change", (next) => {
      if (next !== "active") loseInput();
      activity.notify();
      if (next === "active") reconcileFocus();
    });
    const blur =
      Platform.OS === "android"
        ? AppState.addEventListener("blur", () => {
            loseInput();
            activity.setWindowFocused(false);
          })
        : undefined;
    const focus =
      Platform.OS === "android"
        ? AppState.addEventListener("focus", () => {
            activity.setWindowFocused(true);
            reconcileFocus();
          })
        : undefined;
    actions.current = { selection, close, status, sendKey };

    // Claim synchronously once per instance. Deferring only the reservation lets
    // StrictMode discard its probe without ever creating a native attachment.
    if (!claim.current && consumeTerminal(selection, routeKey)) claim.current = selection;
    if (!selection || claim.current !== selection || !ownsRoute() || !activity.current()) {
      finish({ kind: "rejected" });
    } else {
      queueMicrotask(() => {
        if (!mounted || stopped) return;
        claim.current = null;
        if (!ownsRoute() || !activity.current()) return finish();
        if (!bridge) return finish({ kind: "live", selection, phase: "unavailable" });
        try {
          reserved = bridge.module.reserveHomeTerminal(
            selection.owner,
            selection.macId,
            selection.revision,
          );
        } catch {
          return finish({ kind: "live", selection, phase: "failed" });
        }
        if (!reserved) return finish({ kind: "rejected" });
        if (!ownsRoute() || !activity.current()) return finish();
        setState({ kind: "live", selection, phase: "connecting" });
      });
    }
    return () => {
      mounted = false;
      actions.current = null;
      if (reserved) finish();
      removeBlur();
      removeBack();
      change.remove();
      blur?.remove();
      focus?.remove();
    };
  }, [activity, bridge, hasInputPresentation, navigation, routeKey, selection]);

  function handleStatus(event: NativeSyntheticEvent<TerminalStatus>) {
    const next = readTerminalStatus(event.nativeEvent);
    const current = actions.current;
    if (next && current && current.selection === selection) current.status(next);
  }

  function sendKey(key: TerminalKey) {
    const current = actions.current;
    if (current && current.selection === selection) current.sendKey(key);
  }

  function close() {
    const current = actions.current;
    if (current && current.selection === selection) current.close();
  }

  const admitted = state.kind === "live" ? state : null;
  const phase: TerminalPhase | null = admitted?.phase ?? null;
  const ready = phase === "ready";
  // The native surface stays mounted across a short foreground loss. Unmounting
  // it would destroy the attachment and the shell; a cover hides it instead.
  const showNative =
    admitted !== null &&
    admitted.selection === selection &&
    NativeView !== undefined &&
    isLivePhase(admitted.phase);
  // Keep the screen on only for a visible, active Terminal whose session is
  // actually opening or open. Blur, lock, close, error and unmount all clear it.
  const interactive =
    active &&
    (!hasInputPresentation ||
      (inputState?.state === "active" && inputState.generation >= minimumInputGeneration));
  useTerminalKeepAwake(showNative && ((active && phase === "opening") || (interactive && ready)));

  const actionAccessibilityLabel = ready
    ? gt`End terminal`
    : admitted !== null && isLivePhase(admitted.phase)
      ? gt`Cancel terminal`
      : gt`Close terminal`;

  const describePhase = (
    value: TerminalPhase,
  ): { title: string; detail?: string; busy?: boolean } | null => {
    switch (value) {
      case "connecting":
        return { title: gt`Connecting to your Mac…`, busy: true };
      case "waiting":
      case "opening":
        return { title: gt`Opening the terminal…`, busy: true };
      case "ready":
        return null;
      case "ended":
        return { title: gt`The terminal ended.` };
      case "unavailable":
        return {
          title: gt`Terminal isn’t available on this version.`,
          detail: gt`Update AppShare on both devices and try again.`,
        };
      case "closed":
        return { title: gt`The terminal closed.` };
      case "failed":
        return { title: gt`The terminal couldn’t start.` };
    }
  };

  const copy: { title: string; detail?: string; busy?: boolean } | null =
    state.kind === "rejected"
      ? { title: gt`This Terminal session is no longer available.` }
      : state.kind === "retired"
        ? { title: gt`The terminal closed.` }
        : phase === null
          ? null
          : describePhase(phase);

  function keyLabel(key: TerminalToolbarAction["key"]) {
    switch (key) {
      case "esc":
        return gt`Escape key`;
      case "tab":
        return gt`Tab key`;
      case "up":
        return gt`Arrow up key`;
      case "down":
        return gt`Arrow down key`;
      case "left":
        return gt`Arrow left key`;
      case "right":
        return gt`Arrow right key`;
      case "clear":
        return gt`Clear`;
      default:
        return undefined;
    }
  }

  const showAccessory = interactive && ready && (keyboardVisible || requestedKeys);
  const bottom =
    (interactive && keyboardVisible ? keyboardHeight : insets.bottom) +
    (showAccessory ? TERMINAL_ACCESSORY_HEIGHT : 0);

  return (
    <View style={{ flex: 1, backgroundColor: theme.background }}>
      <TerminalHeader
        ready={interactive && ready}
        label={actionAccessibilityLabel}
        close={close}
        fontMenu={fontMenu}
      />
      <ScreenContent surface="canvas">
        <View style={{ flex: 1, backgroundColor: theme.background }}>
          <View
            style={{
              flex: 1,
              paddingBottom: bottom,
              marginLeft: insets.left + 6,
              marginRight: insets.right + 6,
            }}
          >
            {showNative && admitted !== null ? (
              <View style={{ flex: 1 }}>
                <TerminalSurface
                  pairedView={NativeView}
                  selection={admitted.selection}
                  onStatus={handleStatus}
                  theme={theme}
                  fontSize={fontSize}
                  style={{ flex: 1 }}
                />
                {!(ready ? interactive : active) ? (
                  // Hidden, not unmounted: the attachment and shell stay, while
                  // no cell and no touch is exposed. Native also fences input.
                  <View
                    onStartShouldSetResponder={() => true}
                    style={[StyleSheet.absoluteFill, { backgroundColor: theme.background }]}
                  />
                ) : null}
              </View>
            ) : null}
            {copy !== null ? (
              <View
                style={[
                  StyleSheet.absoluteFill,
                  { justifyContent: "center", alignItems: "center" },
                ]}
              >
                <View style={{ maxWidth: 420, alignItems: "center", padding: 20 }}>
                  {copy.busy ? <ActivityIndicator color={theme.foreground} /> : null}
                  <AppText
                    accessibilityLiveRegion="polite"
                    className="mt-3 text-center text-base"
                    style={{ color: theme.foreground }}
                  >
                    {copy.title}
                  </AppText>
                  {copy.detail ? (
                    <AppText
                      className="mt-2 text-center text-sm"
                      style={{ color: theme.mutedForeground }}
                    >
                      {copy.detail}
                    </AppText>
                  ) : null}
                </View>
              </View>
            ) : null}
            {interactive && ready && !showAccessory ? (
              <View
                style={{
                  minHeight: 48,
                  flexDirection: "row",
                  justifyContent: "flex-end",
                  alignItems: "center",
                  paddingHorizontal: 8,
                }}
              >
                <IconButton
                  accessibilityLabel={gt`Show keyboard`}
                  icon="keyboard"
                  onPress={() => {
                    setRequestedKeys(true);
                    sendKey("keyboard");
                  }}
                />
              </View>
            ) : null}
          </View>
          {showAccessory ? (
            <TerminalAccessory
              hostPlatform="mac"
              terminalTheme={theme}
              pendingModifier={modifier}
              onPress={({ key }) => {
                if (key !== "alt") sendKey(key);
              }}
              keyLabel={keyLabel}
              insets={{
                left: insets.left,
                right: insets.right,
                bottom: keyboardVisible ? 0 : insets.bottom,
              }}
              onDismiss={() => {
                setRequestedKeys(false);
                sendKey("keyboard");
              }}
            />
          ) : null}
        </View>
      </ScreenContent>
    </View>
  );
}
