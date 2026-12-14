import { useIsFocused, useNavigation } from "@react-navigation/native";
import type { RouteProp } from "@react-navigation/native";
import type { NativeStackNavigationProp } from "@react-navigation/native-stack";
import { useGT } from "gt-react-native";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
  type ElementRef,
} from "react";
import { ActivityIndicator, AppState, Pressable, Platform, StyleSheet, View } from "react-native";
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
import { IconButton } from "../../components/ui/IconButton";
import { stepTerminalFontSize } from "../../lib/appearancePreferences";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import {
  TerminalAccessory,
  TERMINAL_ACCESSORY_HEIGHT,
  type TerminalToolbarAction,
  useTerminalFontMenu,
} from "./TerminalAccessory";
import { getMobileTerminalTheme } from "./terminalTheme";
import type { PendingModifier } from "./terminalInput";
import { consumeTerminal, type TerminalSelection } from "../connection/terminalSelection";
import { useHomeTerminalRegistry, useHomeTerminalSnapshot } from "./HomeTerminalProvider";
import { terminalKey } from "./homeTerminalRegistry";
import type { TerminalKey, TerminalPhase } from "./homeTerminalView";

function subscribeToAppState(notify: () => void) {
  const changes = AppState.addEventListener("change", notify);
  // Android reports window focus separately from AppState: the notification
  // shade can blur this screen while the app still reads "active".
  const blur = AppState.addEventListener("blur", notify);
  return () => {
    changes.remove();
    blur.remove();
  };
}

function appIsActive() {
  return AppState.currentState === "active";
}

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
    <HomeTerminalController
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
  backLabel: string;
  endLabel: string;
  onBack: () => void;
  onEnd: () => void;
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
        label={props.backLabel}
        icon={Platform.OS === "ios" ? "chevron.left" : "arrow.left"}
        onPress={props.onBack}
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
        label={props.endLabel}
        icon={props.ready ? "trash" : "xmark"}
        onPress={props.onEnd}
      />
    </View>
  );
}

type Refusal = "another-terminal" | "unavailable" | "rejected";

function HomeTerminalController({
  routeKey,
  selection,
}: {
  readonly routeKey: string;
  readonly selection: TerminalSelection | undefined;
}) {
  const gt = useGT();
  const registry = useHomeTerminalRegistry();
  const snapshot = useHomeTerminalSnapshot();
  const navigation = useNavigation<NativeStackNavigationProp<RootStackParamList>>();
  const isFocused = useIsFocused();
  const appActive = useSyncExternalStore(subscribeToAppState, appIsActive);
  const active = isFocused && appActive;
  const insets = useSafeAreaInsets();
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
  const [owner, setOwner] = useState<string | null>(null);
  const [refusal, setRefusal] = useState<Refusal | null>(null);
  const claimed = useRef<TerminalSelection | null>(null);
  const areaRef = useRef<ElementRef<typeof View>>(null);

  // The press is consumed once; opening the same Mac again resumes the owner
  // already reserved above the navigator instead of reserving a second one.
  /* oxlint-disable react/set-state-in-effect, t3code/no-unreasoned-state-sync -- one admission per press: the result is native registry state, not derivable from props */
  useLayoutEffect(() => {
    if (!selection) {
      setRefusal("rejected");
      return;
    }
    if (claimed.current !== selection) {
      if (!consumeTerminal(selection, routeKey)) {
        setRefusal("rejected");
        return;
      }
      claimed.current = selection;
    }
    const result = registry.open(selection);
    if (result.kind === "opened") {
      setOwner(result.owner);
      setRefusal(null);
    } else if (result.kind === "refused") {
      setOwner(null);
      setRefusal("another-terminal");
    } else {
      setOwner(null);
      setRefusal("unavailable");
    }
  }, [registry, routeKey, selection]);
  /* oxlint-enable react/set-state-in-effect, t3code/no-unreasoned-state-sync */

  // Blur only gates the viewer. The owner and its PTY stay reserved until the
  // explicit trash (or the native session ends on its own).
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the hoisted native view's input gate in step with route focus
  useEffect(() => {
    if (!owner) return;
    if (!active) {
      registry.detach(owner);
      return;
    }
    registry.attach(owner);
    return () => registry.detach(owner);
  }, [active, owner, registry]);

  // The measured content rect is the PTY's size. While the route is hidden the
  // layout may still change (the keyboard dismisses); never resize a hidden
  // terminal from it, and re-measure when the route returns.
  const publishRect = useCallback(() => {
    if (!owner || !active) return;
    areaRef.current?.measureInWindow((x, y, width, height) => {
      if (width > 0 && height > 0) registry.setRect(owner, { x, y, width, height });
    });
  }, [active, owner, registry]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- sizes the hoisted native view from the route's real measured rect
  useLayoutEffect(() => {
    publishRect();
  }, [publishRect]);

  // A push animates the screen into place; a rect measured mid-transition is
  // not the final PTY size. Measure again once the transition settles.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- re-measures after the push settles so the PTY grid is final
  useEffect(() => {
    if (!owner) return;
    return navigation.addListener("transitionEnd", publishRect);
  }, [navigation, owner, publishRect]);

  const key = selection ? terminalKey(selection) : null;
  const session = snapshot.session && snapshot.session.owner === owner ? snapshot.session : null;
  const ended = key && snapshot.ended?.key === key ? snapshot.ended : null;
  const live = session !== null && session.reserved;
  const phase: TerminalPhase | null = session?.phase ?? ended?.phase ?? null;
  const ready = phase === "ready";
  const modifier: PendingModifier | null =
    session?.modifier === "ctrl" || session?.modifier === "meta" ? session.modifier : null;

  const sendKey = (terminalKeyValue: TerminalKey) => {
    if (owner) void registry.sendKey(owner, terminalKeyValue);
  };

  const leave = () => {
    if (navigation.canGoBack()) navigation.goBack();
    else navigation.navigate("Connections");
  };

  const endTerminal = () => {
    if (owner) registry.end(owner);
    leave();
  };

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
    refusal === "another-terminal"
      ? {
          title: gt`Another Terminal is still running.`,
          detail: gt`Open it and end it before starting a new one.`,
        }
      : refusal === "unavailable"
        ? {
            title: gt`Terminal isn’t available on this version.`,
            detail: gt`Update AppShare on both devices and try again.`,
          }
        : refusal === "rejected"
          ? { title: gt`This Terminal session is no longer available.` }
          : phase === null
            ? null
            : describePhase(phase);

  function keyLabel(keyValue: TerminalToolbarAction["key"]) {
    switch (keyValue) {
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

  const showAccessory = ready && (keyboardVisible || requestedKeys);
  const bottom =
    (keyboardVisible ? keyboardHeight : insets.bottom) +
    (showAccessory ? TERMINAL_ACCESSORY_HEIGHT : 0);
  const endLabel = ready ? gt`End terminal` : live ? gt`Cancel terminal` : gt`Close terminal`;

  return (
    <View style={{ flex: 1 }}>
      {live ? null : (
        <View
          pointerEvents="none"
          style={[StyleSheet.absoluteFill, { backgroundColor: theme.background }]}
        />
      )}
      <TerminalHeader
        ready={ready}
        backLabel={gt`Back`}
        endLabel={endLabel}
        onBack={leave}
        onEnd={live ? endTerminal : leave}
        fontMenu={fontMenu}
      />
      <View style={{ flex: 1 }} pointerEvents="box-none">
        <View
          ref={areaRef}
          onLayout={publishRect}
          pointerEvents="box-none"
          style={{
            flex: 1,
            paddingBottom: bottom,
            marginLeft: insets.left + 6,
            marginRight: insets.right + 6,
          }}
        >
          {copy !== null ? (
            <View
              pointerEvents="none"
              style={[StyleSheet.absoluteFill, { justifyContent: "center", alignItems: "center" }]}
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
          {ready && !showAccessory ? (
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
    </View>
  );
}
