import { useIsFocused, useNavigation } from "@react-navigation/native";
import type { NavigationProp, RouteProp } from "@react-navigation/native";
import { useGT } from "gt-react-native";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
  type ComponentRef,
} from "react";
import {
  ActivityIndicator,
  AppState,
  Pressable,
  Platform,
  StyleSheet,
  useWindowDimensions,
  View,
  type NativeSyntheticEvent,
} from "react-native";
import { useKeyboardState } from "react-native-keyboard-controller";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import type { RootStackParamList } from "../../Stack";
import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { useToolbarLayout } from "../../components/ui/useToolbarLayout";
import { AndroidHingeObserver, type Hinge } from "../../native/AndroidHingeObserver";
import { Menu } from "../../components/ui/Menu";
import {
  findAppBarMenuItem,
  menuActionsFromAppBarItems,
} from "../../components/ui/menuActionItems";
import { IconButton } from "../../components/ui/IconButton";
import {
  DuoEdgeRail,
  DuoEdgeRailDivider,
  useDuoEdgeRail,
  useDuoEdgeRailInset,
} from "../../components/ui/DuoEdgeRail";
import { stepTerminalFontSize } from "../../lib/appearancePreferences";
import { DUO_RAIL_TERMINAL_BUTTON_SIZE } from "../../lib/duoRail";
import * as Dialog from "../../components/ui/Dialog";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import {
  clearHomeTerminalHost,
  publishHomeTerminalHost,
  type HomeTerminalFrame,
} from "./HomeTerminalHost";
import {
  TerminalAccessory,
  TERMINAL_ACCESSORY_HEIGHT,
  type TerminalToolbarAction,
  useTerminalFontMenu,
} from "./TerminalAccessory";
import {
  clipToPane,
  foldPane,
  planTerminalChrome,
  terminalHeaderHeights,
  terminalRowHeight,
  TERMINAL_MINIMUM_ROWS,
  TERMINAL_NATIVE_EDGE_INSET,
  TERMINAL_SHELL_BOTTOM_BAR_HEIGHT,
  TERMINAL_SHELL_CORNER_RADIUS,
  TERMINAL_SHELL_EDGE_INSET,
  TERMINAL_SHELL_VERTICAL_INSET,
} from "./homeTerminalLayout";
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

/** The corner key row: one 48 dp touch row above the Terminal. */
const TERMINAL_KEYBOARD_ROW_HEIGHT = 48;

type SessionState =
  | { readonly kind: "idle" }
  | {
      readonly kind: "live";
      readonly selection: TerminalSelection;
      readonly phase: TerminalPhase;
    }
  // This build has no native Terminal bridge: a fact about the installed app,
  // unlike a native "unavailable", which also covers route, renderer and host
  // failures.
  | { readonly kind: "missing-bridge" }
  | { readonly kind: "rejected" }
  | { readonly kind: "retired" };

type LiveTerminal = Readonly<{
  key: string;
  owner: string;
  selection: TerminalSelection;
}>;

// The one live paired-Mac Terminal, keyed by Mac and revision. The inline
// session machine stays the only admission authority: this registry only
// remembers the owner it reserved, so a return for the same Mac never reserves
// again and a different Mac is refused instead of stealing it.
let liveTerminal: LiveTerminal | null = null;
const liveTerminalListeners = new Set<() => void>();

function terminalOwnerKey(selection: Pick<TerminalSelection, "macId" | "revision">) {
  return `${selection.macId}:${selection.revision}`;
}

/** A route param can be a Mirror selection too; only a Terminal press has a string owner. */
function isTerminalPress(value: unknown): value is TerminalSelection {
  return (
    typeof value === "object" &&
    value !== null &&
    "owner" in value &&
    typeof (value as { readonly owner?: unknown }).owner === "string"
  );
}

function publishLiveTerminal(next: LiveTerminal | null) {
  if (liveTerminal === next) return;
  liveTerminal = next;
  for (const listener of liveTerminalListeners) listener();
}

function subscribeLiveTerminal(listener: () => void) {
  liveTerminalListeners.add(listener);
  return () => {
    liveTerminalListeners.delete(listener);
  };
}

function liveTerminalSnapshot() {
  return liveTerminal;
}

export function HomeTerminalRouteScreen({
  route,
}: {
  readonly route: RouteProp<RootStackParamList, "HomeTerminal">;
}) {
  // Re-render when the inline machine reserves or retires its owner: the route
  // has to resume it, or refuse a second Mac, without a second admission. The
  // snapshot is the entry itself so the compiler sees a reactive read.
  const live = useSyncExternalStore(subscribeLiveTerminal, liveTerminalSnapshot);
  const navigation = useNavigation<NavigationProp<RootStackParamList>>();
  const selection = route.params?.selection;
  // Native toolbar callbacks are positional. A copied route must not inherit
  // the previous selection's toolbar, even if the owner string is identical.
  const [visit, setVisit] = useState({ selection, index: 0 });
  // Back on a refusal may return to the owner this route already holds; a new
  // press for another Mac starts the refusal over.
  const [dismissed, setDismissed] = useState<TerminalSelection | undefined>(undefined);
  const mounted = visit.selection;
  // Only the route that already holds the live owner may resume it. A second
  // route instance for the same Mac is refused as well: two native views with
  // one owner would be a second admission.
  const holdsLive = live !== null && mounted !== undefined && live.selection === mounted;
  const incomingKey = selection ? terminalOwnerKey(selection) : null;
  const resumes = holdsLive && incomingKey !== null && live.key === incomingKey;
  const refusedLive = live !== null && incomingKey !== null && !resumes;
  const refused = refusedLive && dismissed !== selection;
  const effective = resumes || (refusedLive && dismissed === selection) ? mounted : selection;
  const restoreHeldOwner = useCallback(() => {
    // This route holds the reservation: Back restores it as the viewer
    // instead of popping the one Terminal that is running.
    if (holdsLive && mounted !== undefined) {
      setDismissed(selection);
      // ownsRoute() reads the route params, so dismissing only locally
      // would leave keys and End refused for the rejected Mac. Put the
      // held owner back; never replace another route's live owner.
      navigation.setParams({ selection: mounted });
      return true;
    }
    return false;
  }, [holdsLive, mounted, navigation, selection]);
  // System Back (Android) removes the route without touching the visible
  // Back button. While the held-owner refusal is shown, popping would
  // unmount the owning route and retire the live reservation. Intercept the
  // removal and run the same restoration instead; a normal viewer pops.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the native beforeRemove interception in step with the live route while the refusal is shown
  useEffect(() => {
    if (!refused || !holdsLive) return;
    const unsubscribe = navigation.addListener("beforeRemove", (e) => {
      e.preventDefault();
      restoreHeldOwner();
    });
    return unsubscribe;
  }, [navigation, refused, holdsLive, restoreHeldOwner]);
  if (!refused && visit.selection !== effective) {
    setVisit({ selection: effective, index: visit.index + 1 });
    return null;
  }
  // One stable tree shape: the refusal is an overlay, never a replacement.
  // Replacing the session element would unmount the live native attachment.
  return (
    // With a live owner the container is transparent to touches; every child
    // (header, copy, cover, refusal) keeps its own hit area.
    <View pointerEvents={live === null ? "auto" : "box-none"} style={{ flex: 1 }}>
      {!refused || holdsLive ? (
        <View
          style={{ flex: 1 }}
          accessibilityElementsHidden={refused}
          importantForAccessibility={refused ? "no-hide-descendants" : "auto"}
          pointerEvents={refused ? "none" : "box-none"}
        >
          <HomeTerminalSession
            key={`${route.key}:${visit.index}`}
            routeKey={route.key}
            // The mounted selection, not the raw param: a resumed owner keeps
            // the exact object its native attachment was opened with.
            selection={visit.selection}
            macName={route.params?.macName ?? ""}
            viewerActive={!refused}
          />
        </View>
      ) : null}
      {refused ? (
        <TerminalRefusal
          onLeave={() => {
            if (restoreHeldOwner()) return;
            if (navigation.canGoBack()) navigation.goBack();
            else navigation.navigate("Connections");
          }}
        />
      ) : null}
    </View>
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
        width: DUO_RAIL_TERMINAL_BUTTON_SIZE,
        height: DUO_RAIL_TERMINAL_BUTTON_SIZE,
        alignItems: "center",
        justifyContent: "center",
        opacity: props.disabled ? 0.36 : pressed ? 0.58 : 1,
      })}
    >
      <SymbolView name={props.icon} size={24} tintColorClassName="accent-foreground" />
    </Pressable>
  );
}

/** Text size: one native options menu in the T3-style chrome, else the two size buttons. */
function TerminalOptionsControl(props: {
  fontMenu: ReturnType<typeof useTerminalFontMenu>;
  /** One native menu, as T3 Mobile's Terminal header has, instead of two inline buttons. */
  asMenu: boolean;
}) {
  const gt = useGT();
  return (
    <>
      {props.asMenu && "items" in props.fontMenu ? (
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
            style={{
              width: DUO_RAIL_TERMINAL_BUTTON_SIZE,
              height: DUO_RAIL_TERMINAL_BUTTON_SIZE,
              alignItems: "center",
              justifyContent: "center",
            }}
          >
            <SymbolView name="terminal" size={24} tintColorClassName="accent-foreground" />
          </View>
        </Menu>
      ) : "items" in props.fontMenu ? (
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
    </>
  );
}

// Keep the actual press targets inside the keyed visit. Native stack items
// route old presses by toolbar position after a route's params are replaced.
function TerminalHeader(props: {
  ready: boolean;
  endLabel: string;
  /** Names the connected Mac under the title, as T3 Mobile's Terminal header does. */
  subtitle: string;
  onBack: () => void;
  onEnd: () => void;
  fontMenu: ReturnType<typeof useTerminalFontMenu>;
  /** Give back the spare vertical band, keeping every control. */
  compact: boolean;
  /** Draw T3 Mobile's Galaxy shell: title with a subtitle and one options menu. */
  shell: boolean;
  /** Present only when the key accessory was collapsed for want of room. */
  onDismissKeyboard?: (() => void) | undefined;
  /** Present only when the corner key row cannot be reserved. */
  onShowKeyboard?: (() => void) | undefined;
}) {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const layout = useToolbarLayout();
  const heights = terminalHeaderHeights({ toolbar: layout, topInset: insets.top });
  const paddingTop = props.compact ? heights.compactPaddingTop : layout.paddingTop;
  const paddingBottom = props.compact ? heights.compactPaddingBottom : layout.paddingBottom;
  return (
    <View
      testID="terminal-header"
      style={{
        flexDirection: "row",
        alignItems: "center",
        paddingLeft: insets.left + 4,
        paddingRight: insets.right + 4,
        paddingTop,
        paddingBottom,
        minHeight: layout.height + paddingTop + paddingBottom,
      }}
    >
      <TerminalBarButton
        label={gt`Back`}
        icon={Platform.OS === "ios" ? "chevron.left" : "arrow.left"}
        onPress={props.onBack}
      />
      {props.shell ? (
        // T3 Mobile's header names what the Terminal is attached to. AppShare
        // has no project, so the subtitle is the connected Mac, never a
        // placeholder like "No project".
        <View style={{ flex: 1, minWidth: 0 }}>
          <AppText accessibilityRole="header" className="text-lg font-t3-medium" numberOfLines={1}>
            {gt({ context: "screen title" })`Terminal`}
          </AppText>
          <AppText
            testID="terminal-subtitle"
            className="text-xs text-foreground-muted"
            numberOfLines={1}
          >
            {props.subtitle}
          </AppText>
        </View>
      ) : (
        <AppText
          accessibilityRole="header"
          className="min-w-0 flex-1 text-lg font-t3-medium"
          numberOfLines={1}
        >
          {gt({ context: "screen title" })`Terminal`}
        </AppText>
      )}
      {props.ready ? (
        <TerminalOptionsControl
          fontMenu={props.fontMenu}
          asMenu={props.shell || Platform.OS === "ios"}
        />
      ) : null}
      {props.onShowKeyboard ? (
        <TerminalBarButton
          label={gt`Show keyboard`}
          icon="keyboard"
          onPress={props.onShowKeyboard}
        />
      ) : null}
      {props.onDismissKeyboard ? (
        <TerminalBarButton
          label={gt`Dismiss keyboard`}
          icon={{ ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }}
          onPress={props.onDismissKeyboard}
        />
      ) : null}
      <TerminalBarButton
        label={props.endLabel}
        icon={props.ready ? "trash" : "xmark"}
        onPress={props.onEnd}
      />
    </View>
  );
}

/**
 * The iPhone Duo's Terminal controls on the flush right-edge rail: Back,
 * text size, End, and Keyboard pinned to the bottom (it stays while the
 * software keyboard is up).
 */
function TerminalDuoRail(props: {
  ready: boolean;
  endLabel: string;
  onBack: () => void;
  onEnd: () => void;
  fontMenu: ReturnType<typeof useTerminalFontMenu>;
  /** `keysOnly`: the key row is up without the IME, so the control closes the row. */
  keyboard: { open: boolean; keysOnly: boolean; onToggle: () => void } | null;
  keyboardHeight: number;
}) {
  const gt = useGT();
  return (
    <DuoEdgeRail
      testID="terminal-duo-rail"
      keyboardHeight={props.keyboardHeight}
      bottom={
        props.keyboard ? (
          <TerminalBarButton
            label={
              props.keyboard.keysOnly
                ? gt`Close keys`
                : props.keyboard.open
                  ? gt`Hide keyboard`
                  : gt`Show keyboard`
            }
            icon={
              props.keyboard.keysOnly
                ? "xmark"
                : props.keyboard.open
                  ? { ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }
                  : "keyboard"
            }
            onPress={props.keyboard.onToggle}
          />
        ) : null
      }
    >
      <TerminalBarButton
        label={gt`Back`}
        icon={Platform.OS === "ios" ? "chevron.left" : "arrow.left"}
        onPress={props.onBack}
      />
      <DuoEdgeRailDivider />
      {props.ready ? (
        <TerminalOptionsControl fontMenu={props.fontMenu} asMenu={Platform.OS === "ios"} />
      ) : null}
      <TerminalBarButton
        label={props.endLabel}
        icon={props.ready ? "trash" : "xmark"}
        onPress={props.onEnd}
      />
    </DuoEdgeRail>
  );
}

/**
 * Shown instead of opening a second Mac. The running Terminal is left exactly
 * as it is: this card only explains the refusal and offers the way out.
 */
function TerminalRefusal({ onLeave }: { readonly onLeave: () => void }) {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const { themeAppearance, themeId } = useAppearancePreferences();
  const theme = getMobileTerminalTheme(themeId, themeAppearance);
  const duoRail = useDuoEdgeRail();
  const railInset = useDuoEdgeRailInset();
  const back = (
    <TerminalBarButton
      label={gt`Back`}
      icon={Platform.OS === "ios" ? "chevron.left" : "arrow.left"}
      onPress={onLeave}
    />
  );
  return (
    <View style={[StyleSheet.absoluteFill, { backgroundColor: theme.background }]}>
      {duoRail ? (
        <DuoEdgeRail testID="terminal-duo-rail">{back}</DuoEdgeRail>
      ) : (
        <View
          style={{
            flexDirection: "row",
            alignItems: "center",
            paddingLeft: insets.left + 4,
            paddingTop: insets.top,
          }}
        >
          {back}
        </View>
      )}
      <View
        style={{
          flex: 1,
          justifyContent: "center",
          alignItems: "center",
          paddingTop: duoRail ? insets.top : 0,
          marginRight: duoRail ? railInset : 0,
        }}
      >
        <View style={{ maxWidth: 420, alignItems: "center", padding: 20 }}>
          <AppText className="text-center text-base" style={{ color: theme.foreground }}>
            {gt`Another Terminal is still running.`}
          </AppText>
          <AppText className="mt-2 text-center text-sm" style={{ color: theme.mutedForeground }}>
            {gt`Open it and end it before starting a new one.`}
          </AppText>
        </View>
      </View>
    </View>
  );
}

type TerminalActions = {
  selection: TerminalSelection | undefined;
  close(): void;
  sendKey(key: TerminalKey): void;
  status(status: TerminalStatus): void;
  reconcileFocus(): void;
  /** The grid is covered: drop queued input and refuse new sends until usable. */
  setMask(masked: boolean): void;
};

function HomeTerminalSession({
  routeKey,
  selection,
  macName,
  viewerActive = true,
}: {
  readonly routeKey: string;
  readonly selection: TerminalSelection | undefined;
  /** The paired Mac's name, from the press that opened this route. */
  readonly macName: string;
  /** False while another route covers this one; gates input only, never life. */
  readonly viewerActive?: boolean;
}) {
  const gt = useGT();
  const navigation = useNavigation<NavigationProp<RootStackParamList>>();
  const isFocused = useIsFocused();
  const insets = useSafeAreaInsets();
  const toolbar = useToolbarLayout();
  const { width: windowWidth, height: windowHeight } = useWindowDimensions();
  // Stage-space crease from the Android posture observer; null after a clear
  // event, never stale. The Terminal keeps its grid on one pane of a bent
  // display just as Mirror does.
  const [androidHinge, setAndroidHinge] = useState<Hinge | null>(null);
  const [frame, setFrame] = useState<HomeTerminalFrame | null>(null);
  const pane = useMemo(
    () =>
      foldPane({
        window: { width: windowWidth, height: windowHeight },
        hinge: androidHinge,
        frame,
      }),
    [androidHinge, frame, windowHeight, windowWidth],
  );
  const duoRail = useDuoEdgeRail();
  // T3 Mobile's Terminal shell is the Galaxy (Android) grammar. The Duo rail
  // and the iPad grammar lay out their own terminals (#80/#81).
  const galaxyShell = Platform.OS === "android" && !duoRail;
  const shellVertical = galaxyShell ? TERMINAL_SHELL_VERTICAL_INSET : 0;
  const [activity] = useState(createTerminalActivity);
  const appActive = useSyncExternalStore(activity.subscribe, activity.current);
  const active = isFocused && appActive;
  const viewer = active && viewerActive;
  const keyboardVisible = useKeyboardState((state) => state.isVisible);
  const keyboardHeight = useKeyboardState((state) => state.height);
  // One keyboard figure for the whole screen: the space the content must clear,
  // the height the rail reserves and the height it draws with. A visible IME
  // owns the bottom even while input presentation is suspended.
  const keyboardInset = keyboardVisible ? Math.max(keyboardHeight, insets.bottom) : insets.bottom;
  const railKeyboard = keyboardVisible ? keyboardHeight : 0;
  // The rail and this reservation must resolve the same keyboard state, or the
  // reserved column and the drawn rail disagree while the IME is up.
  const railInset = useDuoEdgeRailInset(undefined, railKeyboard);
  const [requestedKeys, setRequestedKeys] = useState(false);
  // A hardware keyboard can focus the terminal without showing an IME.
  if (requestedKeys && keyboardVisible) setRequestedKeys(false);
  const { appearance, themeAppearance, themeId, setTerminalFontSize, themeVariables } =
    useAppearancePreferences();
  const fontSize = appearance.terminalFontSize;
  const theme = useMemo(
    () => getMobileTerminalTheme(themeId, themeAppearance),
    [themeId, themeAppearance],
  );
  // T3 Mobile paints the Android Terminal chrome with the app's raised card,
  // so the black Terminal viewport reads as a card inset in it.
  const chromeBackground = galaxyShell ? themeVariables["--color-card-alt"] : theme.background;
  const fontMenu = useTerminalFontMenu({
    fontSize,
    onDecreaseFontSize: () => setTerminalFontSize(stepTerminalFontSize(fontSize, -1)),
    onIncreaseFontSize: () => setTerminalFontSize(stepTerminalFontSize(fontSize, 1)),
  });
  const [modifier, setModifier] = useState<PendingModifier | null>(null);
  // The native grid's measured cell height, once its ready status reports it.
  // Before that the 1.35 em estimate stands in; a large Android font scale
  // makes that estimate optimistic, so the report is what the mask trusts.
  const [nativeCellHeight, setNativeCellHeight] = useState<number | null>(null);
  const bridge = useMemo(() => resolveHomeTerminal(), []);
  const hasInputPresentation =
    typeof bridge?.module.sendHomeTerminalKeyForPresentation === "function";
  const [inputState, setInputState] = useState<TerminalStatus["input"]>();
  const [minimumInputGeneration, setMinimumInputGeneration] = useState(1);
  const [state, setState] = useState<SessionState>({ kind: "idle" });
  const claim = useRef<TerminalSelection | null>(null);
  const actions = useRef<TerminalActions | null>(null);
  // The native view lives below the navigator (HomeTerminalHost); this route
  // measures the exact content rect it must occupy.
  const areaRef = useRef<ComponentRef<typeof View>>(null);
  // Yoga clamps a negative budget to zero instead of reporting it, so an empty
  // rect is a real state: the last frame is kept but never shown.
  const [measuredEmpty, setMeasuredEmpty] = useState(false);
  // Only the newest measurement may move the native view. A callback from a
  // layout that no longer exists would otherwise put it back under the IME.
  const measureEpoch = useRef(0);
  const measureArea = useCallback(() => {
    const epoch = ++measureEpoch.current;
    areaRef.current?.measureInWindow((x, y, width, height) => {
      if (epoch !== measureEpoch.current) return;
      if (!(width > 0 && height > 0)) {
        setMeasuredEmpty(true);
        return;
      }
      setMeasuredEmpty(false);
      // A parent-only origin shift (a 180° rotation swaps the insets without
      // resizing this view) keeps the numbers equal; never republish them.
      setFrame((current) =>
        current !== null &&
        current.x === x &&
        current.y === y &&
        current.width === width &&
        current.height === height
          ? current
          : { x, y, width, height },
      );
    });
  }, []);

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
    let maskedNow = false;
    const queue: TerminalKey[] = [];

    function ownsRoute() {
      if (!mounted || !navigation.isFocused()) return false;
      const stack = navigation.getState();
      const top = stack.routes[stack.index];
      if (top?.key !== routeKey || top.name !== "HomeTerminal") return false;
      // The reservation is the truth. Params can already point at a refused or
      // resumed press while this route still holds the live owner, and a copied
      // route can never match: the exact owner is the one we reserved.
      if (selection !== undefined && liveTerminal?.owner === selection.owner) return true;
      const selected = top.params && "selection" in top.params ? top.params.selection : undefined;
      return selected === selection;
    }

    function maySend() {
      return (
        !maskedNow &&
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

    // A covered grid is not an input surface: drop what is queued and hold the
    // gate until a usable measurement returns. The owner, the attachment and
    // the shell stay; only this gate and the native viewer flag change.
    function setMask(next: boolean) {
      if (maskedNow === next) return;
      maskedNow = next;
      if (next) discardInput();
      else reconcileFocus();
    }

    function finish(next: SessionState = { kind: "retired" }) {
      if (stopped) return;
      stopped = true;
      claim.current = null;
      discardInput();
      // A press that arrived while this owner was live must not start after
      // it: its handoff dies with the owner it was refused or resumed against.
      // Another route's press is left alone.
      const stack = navigation.getState();
      const top = stack.routes[stack.index];
      if (top?.key === routeKey && top.name === "HomeTerminal" && selection) {
        const pressed = top.params && "selection" in top.params ? top.params.selection : undefined;
        // Only a Terminal press has an owner; a Mirror selection is not ours.
        if (pressed !== undefined && pressed !== selection && isTerminalPress(pressed)) {
          consumeTerminal(pressed, routeKey);
        }
      }
      if (reserved && selection) {
        reserved = false;
        if (liveTerminal?.owner === selection.owner) publishLiveTerminal(null);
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
        // finish just retired our own live entry, so only the route's place is
        // checked here, not the params it may already have replaced.
        const stack = navigation.getState();
        const top = stack.routes[stack.index];
        if (
          !mounted ||
          !navigation.isFocused() ||
          top?.key !== routeKey ||
          top.name !== "HomeTerminal"
        )
          return;
        if (navigation.canGoBack()) navigation.goBack();
        else navigation.navigate("Connections");
      } finally {
        closing = false;
      }
    }

    function status(value: TerminalStatus) {
      if (stopped || !reserved || !selection || value.owner !== selection.owner) return;
      // A covered route still owns its session: a status while hidden updates
      // state. Only a native final phase retires it.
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
      const reportedCellHeight = value.cellHeight;
      if (reportedCellHeight !== undefined) {
        // The renderer's own cell (font scale and density included) replaces
        // the estimate the mask would otherwise trust.
        setNativeCellHeight((previous) =>
          previous === reportedCellHeight ? previous : reportedCellHeight,
        );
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

    // Navigation blur is not an exit: a covering screen keeps the owner, its
    // attachment and its shell, and the viewer prop gates input. Only a real
    // dismiss, the explicit end, a cancellation or a native final phase retires.
    // A background keeps an opened owner too, but retires an unopened one.
    function loseInput() {
      focusRead = null;
      discardInput();
      if (hasInputPresentation && input?.state === "active") {
        // JS focus returning is not a native resume. The prior presentation
        // is stale even when the native suspend event is still queued.
        minimumGeneration = Math.max(minimumGeneration, input.generation + 1);
        setMinimumInputGeneration(minimumGeneration);
      }
      if (phase !== "ready") finish();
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
    actions.current = { selection, close, status, sendKey, reconcileFocus, setMask };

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
        if (!bridge) return finish({ kind: "missing-bridge" });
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
        publishLiveTerminal({
          key: terminalOwnerKey(selection),
          owner: selection.owner,
          selection,
        });
        setState({ kind: "live", selection, phase: "connecting" });
      });
    }
    // A pop retires here, at unmount, after the pop animation. There is no
    // beforeRemove listener: that event also fires for a dismissal another
    // listener can still prevent, and a prevented dismissal must never end
    // the owner. An explicit end retires synchronously before navigating.
    return () => {
      mounted = false;
      actions.current = null;
      if (reserved) finish();
      change.remove();
      blur?.remove();
      focus?.remove();
    };
  }, [activity, bridge, hasInputPresentation, navigation, routeKey, selection]);

  const handleStatus = useCallback(
    (event: NativeSyntheticEvent<TerminalStatus>) => {
      const next = readTerminalStatus(event.nativeEvent);
      const current = actions.current;
      if (next && current && current.selection === selection) current.status(next);
    },
    [selection],
  );

  const admitted = state.kind === "live" ? state : null;
  const phase: TerminalPhase | null = admitted?.phase ?? null;
  const ready = phase === "ready";
  // The native surface stays mounted across a short foreground loss. Unmounting
  // it would destroy the attachment and the shell; a cover hides it instead.
  const showNative =
    admitted !== null &&
    admitted.selection === selection &&
    bridge !== null &&
    isLivePhase(admitted.phase);
  // Keep the screen on only for a visible, active Terminal whose session is
  // actually opening or open. Blur, lock, close, error and unmount all clear it.
  const interactive =
    viewer &&
    (!hasInputPresentation ||
      (inputState?.state === "active" && inputState.generation >= minimumInputGeneration));
  useTerminalKeepAwake(showNative && ((viewer && phase === "opening") || (interactive && ready)));

  // The Android canvas clips 8 dp at each vertical edge of its own bounds; the
  // iOS viewport draws flush. A row budget that ignores it counts cells nobody
  // can see.
  const nativeInset = Platform.OS === "android" ? TERMINAL_NATIVE_EDGE_INSET * 2 : 0;
  // The native grid floor is two complete rows on both platforms, so the
  // header and accessory may never eat into it. The accessory goes first, then
  // the header's spare band, so a short Galaxy window keeps a live shell and a
  // reachable Dismiss instead of a zero-height grid.
  const lineHeight = terminalRowHeight(fontSize, nativeCellHeight);
  const header = duoRail
    ? { full: insets.top, compact: insets.top }
    : terminalHeaderHeights({ toolbar, topInset: insets.top });
  const chrome = planTerminalChrome({
    // The shell's viewport inset is real chrome around the grid.
    height: windowHeight - shellVertical,
    headerFull: header.full,
    headerCompact: header.compact,
    keyboard: keyboardVisible ? keyboardInset : 0,
    bottomInset: insets.bottom,
    accessory: TERMINAL_ACCESSORY_HEIGHT,
    lineHeight,
    minimumRows: TERMINAL_MINIMUM_ROWS,
    nativeInset,
  });

  // The measured rect, clipped to the pane a bent display leaves for the grid.
  const bounded = frame === null ? null : clipToPane(frame, pane);
  // The native floor: two complete rows plus the canvas clip.
  const gridFloor = TERMINAL_MINIMUM_ROWS * lineHeight + nativeInset;
  // The corner key row is real chrome, so it is only reserved when the grid
  // keeps that floor under it. Its budget comes from the window, never from
  // the row's own measurement: a row judged against the rect it shrinks masks
  // itself away, regains the height and returns, forever.
  const contentHeight =
    windowHeight -
    shellVertical -
    (chrome.compactHeader ? header.compact : header.full) -
    (keyboardVisible ? keyboardInset : insets.bottom);
  // The Galaxy shell's bottom bar is 56 dp where the older grammar has a 48 dp
  // corner row; both are budgeted before being shown, never against their own
  // measurement.
  const keyboardRowFits =
    contentHeight -
      (galaxyShell ? TERMINAL_SHELL_BOTTOM_BAR_HEIGHT : TERMINAL_KEYBOARD_ROW_HEIGHT) >=
    gridFloor;
  // Masked means "do not trust what is drawn now": an empty measurement, no
  // room for the native grid's two complete rows, or a rect that fell through
  // the crease. The owner and its last usable frame stay; the picture is
  // covered and every input path is held until a fresh measurement arrives.
  const masked =
    measuredEmpty ||
    !chrome.minimumRowsFit ||
    bounded === null ||
    bounded.width <= 0 ||
    bounded.height < gridFloor;
  // Keys are input too: the accessory, the header's Dismiss and the Duo rail
  // all come through here, and none may reach the Mac under a mask.
  function sendKey(key: TerminalKey) {
    if (masked) return;
    const current = actions.current;
    if (current && current.selection === selection) current.sendKey(key);
  }

  const wantsAccessory = !masked && interactive && ready && (keyboardVisible || requestedKeys);
  const showAccessory = wantsAccessory && chrome.accessory;
  const accessoryCollapsed = wantsAccessory && !chrome.accessory;
  // One trigger, two placements: the corner row when the grid can spare it,
  // otherwise the header, so the keyboard stays reachable without covering a
  // single cell.
  const keyTrigger = interactive && ready && !masked && !wantsAccessory && !duoRail;
  const showKeyboardRow = keyTrigger && keyboardRowFits;
  const showHeaderKeyboard = keyTrigger && !keyboardRowFits;

  // Hold the route's input gate in step with the mask. The host suspends the
  // native editor; this covers the keys the route itself sends.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- mirrors the derived mask into the session machine's input gate
  useLayoutEffect(() => {
    const current = actions.current;
    if (current && current.selection === selection) current.setMask(masked);
  }, [masked, selection]);

  // Re-measure when the viewer returns; an actual layout change arrives as
  // the area's own onLayout. Never while a covering screen may be resizing
  // this one from under it.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the hoisted native view on the route's real measured rect
  useLayoutEffect(() => {
    if (!viewer || windowWidth <= 0 || windowHeight <= 0) return;
    measureArea();
  }, [measureArea, viewer, windowHeight, windowWidth]);

  // A covering route keeps the session but drops focus reconciliation, and
  // returning is not an AppState event: a minimum generation raised while
  // hidden would otherwise cover input forever. Retry the exact native read.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- retries native focus reconciliation when this route is the viewer again
  useEffect(() => {
    if (!isFocused || !viewerActive) return;
    const current = actions.current;
    if (current && current.selection === selection) current.reconcileFocus();
  }, [isFocused, selection, viewerActive]);

  // Each selection gets its own keyed session. Keep the native grid on its
  // last usable pane while covered, even if the next measurement spans a fold.
  const lastUsableFrame = useRef<HomeTerminalFrame | null>(null);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the native host's view in step with this route's admitted session until it retires
  useLayoutEffect(() => {
    if (!showNative || admitted === null) return;
    const hostFrame = masked ? lastUsableFrame.current : bounded;
    if (hostFrame === null) return;
    lastUsableFrame.current = hostFrame;
    publishHomeTerminalHost({
      selection: admitted.selection,
      viewerActive: viewer,
      theme,
      fontSize,
      frame: hostFrame,
      masked,
      onStatus: handleStatus,
    });
    return () => clearHomeTerminalHost(admitted.selection.owner);
  }, [admitted, bounded, fontSize, handleStatus, masked, showNative, theme, viewer]);

  const leaveConfirmed = useRef(false);

  // One owned confirmation at a time: each opening owns its token, so a late
  // release from an older dialog can never clear a newer hold. The native hold
  // keeps the 120s foreground bound from ending the shell under a pending
  // answer; the dialog itself still guards the ending.
  const confirmation = useRef(0);
  const confirmEnding = useCallback(
    (request: Dialog.ConfirmDialogRequest) => {
      const token = ++confirmation.current;
      const owner = selection?.owner;
      const module = bridge?.module;
      const hold = (held: boolean) => {
        if (!module || owner === undefined) return;
        try {
          module.holdHomeTerminalConfirmation?.(owner, token, held);
        } catch {
          // An unavailable hold only restores the bounded foreground policy.
        }
      };
      hold(true);
      Dialog.confirm({
        ...request,
        onCancel: () => hold(false),
        onConfirm: () => {
          hold(false);
          request.onConfirm();
        },
      });
    },
    [bridge, selection],
  );

  // Ending is deliberate: a ready Terminal asks before its native owner is
  // retired. A session that has not opened yet is only cancelled, which its
  // "Cancel terminal" label already says.
  function close() {
    const current = actions.current;
    if (!current || current.selection !== selection) return;
    if (!ready) {
      current.close();
      return;
    }
    confirmEnding({
      title: gt`End terminal?`,
      message: gt`This ends the Terminal session, so anything running in it on your Mac stops.`,
      confirmText: gt`End terminal`,
      destructive: true,
      onConfirm: () => {
        // The confirmed end navigates next; its removal must not ask again.
        // The bypass is armed for this call only: if that navigation does not
        // happen, the next Back must still ask.
        leaveConfirmed.current = true;
        try {
          current.close();
        } finally {
          leaveConfirmed.current = false;
        }
      },
    });
  }

  // Dismissing the route is an ending too: unmount retires the native owner.
  // Back therefore explains that before it leaves a ready shell, while a
  // session that has not opened yet stays a quiet cancellation (like its
  // "Cancel terminal" control). Swipe-back is disabled for this route, and a
  // refusal overlay handles its own removal.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the native removal guard on the live session
  useEffect(() => {
    if (!viewerActive || !ready) return;
    const unsubscribe = navigation.addListener("beforeRemove", (event) => {
      if (leaveConfirmed.current) return;
      event.preventDefault();
      confirmEnding({
        title: gt`Leave terminal?`,
        message: gt`Leaving ends this Terminal session too, so anything running in it on your Mac stops.`,
        cancelText: gt`Stay`,
        confirmText: gt`Leave and end`,
        destructive: true,
        onConfirm: () => {
          // The navigator may skip an already-visited route or another guard
          // may hold the removal, so the bypass lives only for this call.
          // Left armed, it would let the next Back leave unasked.
          leaveConfirmed.current = true;
          try {
            navigation.dispatch(event.data.action);
          } finally {
            leaveConfirmed.current = false;
          }
        },
      });
    });
    return unsubscribe;
  }, [confirmEnding, gt, navigation, ready, viewerActive]);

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
        // Native reports this for route, renderer and host failures too: it is
        // no evidence that the installed version is missing anything.
        return {
          title: gt`Terminal isn’t available right now.`,
          detail: gt`Try again in a moment.`,
        };
      case "closed":
        return { title: gt`The terminal closed.` };
      case "failed":
        return { title: gt`The terminal couldn’t start.` };
    }
  };

  const copy: { title: string; detail?: string; busy?: boolean } | null =
    state.kind === "missing-bridge"
      ? {
          title: gt`Terminal isn’t available on this version.`,
          detail: gt`Update AppShare on this device and try again.`,
        }
      : state.kind === "rejected"
        ? { title: gt`This Terminal session is no longer available.` }
        : state.kind === "retired"
          ? { title: gt`The terminal closed.` }
          : phase === null
            ? null
            : describePhase(phase);

  function keyLabel(key: TerminalToolbarAction["key"]) {
    return key === "clear" ? gt`Clear` : undefined;
  }

  const leave = () => {
    // A ready session is guarded by beforeRemove: this only starts the
    // dismissal, and the dialog decides whether it ends the Terminal.
    if (navigation.canGoBack()) navigation.goBack();
    else navigation.navigate("Connections");
  };
  const toggleKeys = () => {
    if (masked) return;
    setRequestedKeys(!wantsAccessory);
    sendKey("keyboard");
  };
  // On the Duo the rail owns every control and the terminal fills the rest.
  // The shared resolver reserves the band once, including its fallback.
  const railRight = duoRail ? railInset : insets.right;
  // Clear every bottom obstruction once: the IME while it is up (even if input
  // is momentarily suspended), otherwise the home indicator; plus the key row.
  const bottom = keyboardInset + (showAccessory ? TERMINAL_ACCESSORY_HEIGHT : 0);
  // In book posture the key row stays on the same page as the grid: a crease
  // through the middle of a key run is not a usable control. A tabletop pane
  // spans the width, so it leaves these insets alone.
  const bookPage = androidHinge?.orientation === "vertical" ? pane : null;
  const accessoryLeft = bookPage !== null && bookPage.x > 0 ? bookPage.x : insets.left;
  const accessoryRight =
    bookPage !== null && bookPage.x === 0 ? windowWidth - bookPage.width : railRight;
  // The native Terminal lives in the host under this route: while it is the
  // live, interactive surface, the column over it must not capture touches.
  // The header band, the copy, the refusal card and the inactive cover keep
  // their own hit areas.
  const hole = showNative && interactive;

  return (
    // The hoisted native view draws under this route; only the header band and
    // the non-terminal states paint, so the Terminal stays visible through it.
    <View
      pointerEvents={hole ? "box-none" : "auto"}
      style={{ flex: 1, backgroundColor: showNative ? "transparent" : theme.background }}
    >
      {/* Posture observer takes no touches and reports window-local bounds, so
          the grid can stay on one pane of a bent display. A cleared fold is a
          flat layout again. */}
      <AndroidHingeObserver
        onChange={(hinge, windowHinge) => setAndroidHinge(windowHinge ?? hinge)}
      />
      {duoRail ? (
        <View style={{ height: insets.top, backgroundColor: theme.background }} />
      ) : (
        <View style={{ backgroundColor: galaxyShell ? chromeBackground : theme.background }}>
          <TerminalHeader
            ready={interactive && ready}
            endLabel={actionAccessibilityLabel}
            subtitle={macName}
            shell={galaxyShell}
            onBack={leave}
            onEnd={close}
            fontMenu={fontMenu}
            compact={chrome.compactHeader}
            onShowKeyboard={
              showHeaderKeyboard
                ? () => {
                    setRequestedKeys(true);
                    sendKey("keyboard");
                  }
                : undefined
            }
            onDismissKeyboard={
              accessoryCollapsed
                ? () => {
                    setRequestedKeys(false);
                    sendKey("keyboard");
                  }
                : undefined
            }
          />
        </View>
      )}
      <View pointerEvents={hole ? "box-none" : "auto"} style={{ flex: 1 }}>
        <View
          // The margins follow the insets, so a 180° rotation moves this view
          // without resizing the area below: only this layout reports it.
          onLayout={viewer ? measureArea : undefined}
          pointerEvents={hole ? "box-none" : "auto"}
          style={{
            flex: 1,
            paddingBottom: bottom,
            // The grid runs to the screen edge: a gutter here is a gray band
            // beside the Terminal, since this route stays transparent over it.
            marginLeft: insets.left,
            marginRight: railRight,
          }}
        >
          <View style={{ flex: 1, flexDirection: "row" }}>
            {galaxyShell ? (
              // The chrome column beside the Terminal card.
              <View
                testID="terminal-shell-chrome"
                style={{
                  width: TERMINAL_SHELL_EDGE_INSET,
                  backgroundColor: chromeBackground,
                }}
              />
            ) : null}
            <View style={{ flex: 1 }}>
              <View style={{ flex: 1, margin: galaxyShell ? TERMINAL_SHELL_CORNER_RADIUS : 0 }}>
                {galaxyShell ? (
                  <>
                    {/* The ring's outer corners are the card slot's corners:
                        fill them with chrome so no sliver stays transparent
                        over the screen below. */}
                    {[
                      { left: -TERMINAL_SHELL_CORNER_RADIUS, top: -TERMINAL_SHELL_CORNER_RADIUS },
                      { right: -TERMINAL_SHELL_CORNER_RADIUS, top: -TERMINAL_SHELL_CORNER_RADIUS },
                      {
                        left: -TERMINAL_SHELL_CORNER_RADIUS,
                        bottom: -TERMINAL_SHELL_CORNER_RADIUS,
                      },
                      {
                        right: -TERMINAL_SHELL_CORNER_RADIUS,
                        bottom: -TERMINAL_SHELL_CORNER_RADIUS,
                      },
                    ].map((corner) => (
                      <View
                        key={Object.keys(corner).join("-")}
                        pointerEvents="none"
                        style={{
                          position: "absolute",
                          width: TERMINAL_SHELL_CORNER_RADIUS,
                          height: TERMINAL_SHELL_CORNER_RADIUS,
                          backgroundColor: chromeBackground,
                          ...corner,
                        }}
                      />
                    ))}
                    {/* The Terminal card's rounded edge. Its square inner edge
                        is the native grid, so no cell is ever covered. */}
                    <View
                      testID="terminal-viewport"
                      pointerEvents="none"
                      style={{
                        position: "absolute",
                        left: -TERMINAL_SHELL_CORNER_RADIUS,
                        top: -TERMINAL_SHELL_CORNER_RADIUS,
                        right: -TERMINAL_SHELL_CORNER_RADIUS,
                        bottom: -TERMINAL_SHELL_CORNER_RADIUS,
                        borderWidth: TERMINAL_SHELL_CORNER_RADIUS,
                        borderColor: theme.background,
                        borderRadius: TERMINAL_SHELL_CORNER_RADIUS,
                      }}
                    />
                  </>
                ) : null}
                <View
                  ref={areaRef}
                  onLayout={viewer ? measureArea : undefined}
                  pointerEvents={hole ? "box-none" : "auto"}
                  style={{ flex: 1 }}
                >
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
                  {showNative && !(ready ? interactive : active) ? (
                    // Covers, never unmounts: the attachment and shell stay in the
                    // host while no cell and no touch is exposed. Native also fences.
                    <View
                      onStartShouldSetResponder={() => true}
                      style={[StyleSheet.absoluteFill, { backgroundColor: theme.background }]}
                    />
                  ) : null}
                </View>
              </View>
            </View>
            {galaxyShell ? (
              <View
                testID="terminal-shell-chrome"
                style={{
                  width: TERMINAL_SHELL_EDGE_INSET,
                  backgroundColor: chromeBackground,
                }}
              />
            ) : null}
          </View>
          {showKeyboardRow ? (
            // T3 Mobile's Android bottom bar on the Galaxy shell: the keyboard
            // toggle sits at the right end. There is no "Attach output" here
            // because the AppShare Terminal has no capture step. The older
            // grammar keeps its Terminal-colored 48 dp corner row.
            <View
              testID={galaxyShell ? "terminal-bottom-bar" : undefined}
              style={{
                minHeight: galaxyShell
                  ? TERMINAL_SHELL_BOTTOM_BAR_HEIGHT
                  : TERMINAL_KEYBOARD_ROW_HEIGHT,
                flexDirection: "row",
                justifyContent: "flex-end",
                alignItems: "center",
                paddingHorizontal: 8,
                backgroundColor: galaxyShell ? chromeBackground : theme.background,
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
            onPaste={() => sendKey("paste")}
            keyLabel={keyLabel}
            insets={{
              left: accessoryLeft,
              right: accessoryRight,
              bottom: keyboardVisible ? 0 : insets.bottom,
            }}
            {...(duoRail
              ? {}
              : {
                  onDismiss: () => {
                    setRequestedKeys(false);
                    sendKey("keyboard");
                  },
                })}
          />
        ) : null}
      </View>
      {duoRail ? (
        <TerminalDuoRail
          ready={interactive && ready}
          endLabel={actionAccessibilityLabel}
          onBack={leave}
          onEnd={close}
          fontMenu={fontMenu}
          keyboard={
            interactive && ready && !masked
              ? {
                  open: wantsAccessory,
                  keysOnly: wantsAccessory && !keyboardVisible,
                  onToggle: toggleKeys,
                }
              : null
          }
          keyboardHeight={railKeyboard}
        />
      ) : null}
    </View>
  );
}
