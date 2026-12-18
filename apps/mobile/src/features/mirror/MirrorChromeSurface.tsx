/**
 * The Mirror chrome surfaces from the Neon rail spec §4: top bar, corner
 * buttons, the Duo's floating or edge controls and the help sheet. `deriveMirrorChrome`
 * decides placement; these components only draw the rects and report presses.
 */

import { useGT } from "gt-react-native";
import type { ElementRef, ReactNode, Ref } from "react";
import { useEffect, useRef, useState } from "react";
import {
  AccessibilityInfo,
  Animated,
  Easing,
  Platform,
  Pressable,
  ScrollView,
  View,
} from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { DuoRailSurface } from "../../components/ui/DuoRailSurface";
import {
  DUO_RAIL_BUTTON_SIZE,
  DUO_RAIL_DIVIDER_HEIGHT,
  DUO_RAIL_DIVIDER_WIDTH,
  DUO_RAIL_GAP,
  type DuoRailLayout,
} from "../../lib/duoRail";
import type { MirrorInputMode } from "../../../modules/appshare-mirror/src/index.ts";
import { galaxyTopBarSlots } from "./mirrorChrome.ts";
import type { MirrorRect } from "./mirrorLayout.ts";
import { useReduceMotion } from "./mirrorReduceMotion.ts";
import { MirrorCommandStrip } from "./MirrorCommandStrip";
import type { MirrorModifierBits } from "./mirrorCommandKeys.ts";
import { MirrorMicButton } from "./MirrorMicButton";
import type { MicrophoneNotice, MicrophoneState } from "./MicrophoneControl.ts";

const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

/** Neon spec §3.1: fixed round target — 48 dp on Android, 44 pt on iOS. */
const ROUND_SIZE = "size-11 android:size-12";

/** Neon spec §6.1: chrome icon optical size — 22 dp Android, 18 pt iOS. */
const ROUND_ICON_SIZE = Platform.OS === "android" ? 22 : 18;

/** Neon spec §5.2: overflow row leading icon — 20 dp Android, 16 pt iOS. */
const MENU_ICON_SIZE = Platform.OS === "android" ? 20 : 16;

/** Neon spec §6.1: secondary-destructive X icon — rose tint, never solid red. */
const DESTRUCTIVE_ICON_TINT = Platform.OS === "ios" ? "accent-[#FF6961]" : "accent-[#FF8A8D]";

/**
 * A decorative chrome glyph: never its own TalkBack stop. The owning
 * button or row label carries the announcement, so the icon hides from the
 * accessibility tree on both platforms.
 */
function HiddenIcon(props: { readonly children: ReactNode }) {
  return (
    <View accessibilityElementsHidden importantForAccessibility="no-hide-descendants">
      {props.children}
    </View>
  );
}

/** Neon spec §6.2: active toggle fill — M3 primary Android, iOS blue. */
const ACTIVE_FILL = Platform.OS === "ios" ? "bg-[#0A84FF]" : "bg-primary";

/**
 * The fixed foregrounds of the always-dark chrome, the same pairs as the help
 * sheet. These surfaces stay dark in every appearance, so they cannot ride
 * the theme's `foreground` roles: in the light theme those measure ~1.05:1 on
 * the round button and ~1.14:1 on the menu.
 */
const CHROME_TITLE_TEXT = "text-[#F5F5F5]";
const CHROME_BODY_TEXT = "text-[#BFC1C7]";
const CHROME_TITLE_TINT = "accent-[#F5F5F5]";
const CHROME_BODY_TINT = "accent-[#BFC1C7]";

/**
 * The selected choice pill: white 13 pt labels need 4.5:1, which the iOS blue
 * (3.65:1) does not hold. The darker fill does (5.65:1) on both platforms.
 */
const CHOICE_SELECTED_FILL = "bg-[#0064CE]";

/** Neon spec §6.2: disabled icon past the 0.38 wash. */
const DISABLED_ICON_TINT = Platform.OS === "ios" ? "accent-[#8E8E93]" : "accent-[#818181]";

/** Neon spec §3.1: bar edge inset — 12 dp Android, 16 pt iPad. */
const BAR_INSET = Platform.OS === "ios" ? "px-4" : "px-3";

/** The bar row's item gap (`gap-1`) and the target it draws, in points. */
const BAR_GAP = 4;
const BAR_ROUND = Platform.OS === "android" ? 48 : 44;
const BAR_EDGE = Platform.OS === "android" ? 12 : 16;

/**
 * The display pill's fixed width: `px-2` on both sides, the 28 pt avatar, the
 * 12 pt chevron and the two 6 pt gaps between them. Only the name flexes.
 */
const DISPLAY_PILL_FIXED = 2 * 8 + 28 + 2 * 6 + 12;

/**
 * The narrowest name worth drawing: about eight letters, so a short name fits
 * whole and a long one still shows both ends. A portrait iPhone keeps its name;
 * a short landscape with every button in the bar drops it.
 */
const MIRROR_BAR_NAME_MIN = 64;

/**
 * The room the display name can keep in the horizontal bar, measured from the bar itself:
 * inner width after edge insets, minus every round target beside the pill (each costs its
 * target and one gap) and the pill's fixed parts. It reads what is drawn, never a device, so a
 * folded Help, Input or Keyboard gives the name room and a new round item takes it back.
 */
function topBarNameRoom(options: {
  readonly width: number;
  readonly roundTargets: number;
  readonly round: number;
  readonly inset: number;
}): number {
  const { width, roundTargets, round, inset } = options;
  return (
    width - 2 * inset - roundTargets * round - DISPLAY_PILL_FIXED - (roundTargets + 1) * BAR_GAP
  );
}

/**
 * Neon spec §6.1: the tonal circle both grammars rest on
 * (`#222326` surfaceContainerHigh, no heavy border).
 */
const ROUND_BUTTON = `${HIT_TARGET} ${ROUND_SIZE} items-center justify-center rounded-full`;

/** Neon spec §6.1: the press shrink for the round chrome buttons. */
const PRESS_SCALE = 0.96;

/**
 * The press shrink runs 120 ms: a class-based `active:scale-` carries no
 * duration, so the shrink is an Animated ease-out instead.
 */
const PRESS_DURATION_MS = 120;

/**
 * A Pressable that accepts Animated styles. A plain Pressable hands its style
 * to View, whose transform validation rejects an Animated.Value.
 */
const AnimatedPressable = Animated.createAnimatedComponent(Pressable);

export type MirrorChromeActions = {
  readonly displayButtonRef?: Ref<ElementRef<typeof Pressable>>;
  /** The `?` trigger, so closing the help sheet can return focus to it. */
  readonly helpButtonRef?: Ref<ElementRef<typeof Pressable>>;
  /** The More trigger: a card opened from its menu returns focus here. */
  readonly overflowButtonRef?: Ref<ElementRef<typeof Pressable>>;
  readonly displayName: string;
  readonly displayDisabled: boolean;
  readonly onOpenDisplay: () => void;
  readonly onDisconnect: () => void;
  readonly onHelp: () => void;
  readonly onOverflow: () => void;
  readonly helpVisible: boolean;
  /** The anchored surfaces those items open, so each one reports expanded. */
  readonly displayOpen?: boolean;
  readonly helpOpen?: boolean;
  readonly overflowOpen?: boolean;
  /**
   * The session microphone, in the same place in every grammar. Absent while
   * the session offers no microphone; the button itself decides its enabled
   * and on state from the Mac's answers.
   */
  readonly microphone?: MirrorMicrophoneControl | null;
};

/** The stage owns the state and the wire command; the chrome only mounts it. */
export type MirrorMicrophoneControl = {
  readonly state: MicrophoneState;
  readonly onPress: () => void;
};

export type MirrorKeyboardControl = {
  readonly checked: boolean;
  readonly disabled: boolean;
  readonly onToggle: () => void;
  /** Only the key row is open (no IME): the press closes the row. */
  readonly keysOnly?: boolean;
};

/** Direct Touch or Trackpad, one press away instead of two levels into ⋯. */
export type MirrorInputModeToggle = {
  readonly mode: MirrorInputMode;
  readonly disabled: boolean;
  readonly onSelect: (mode: MirrorInputMode) => void;
};

/**
 * The mounted microphone button. Its label already carries off/on, so a
 * fallback notice - trust, refusal, stop, replacement - is announced to the
 * screen reader when it changes instead of being drawn as chrome text.
 */
function SessionMicControl(props: { readonly control: MirrorMicrophoneControl }) {
  const gt = useGT();
  const notice = props.control.state.notice;
  const announced = useRef<MicrophoneNotice>(null);
  // Announcing to the OS accessibility service is an external sync, not state.
  useEffect(() => {
    if (notice === announced.current) return;
    announced.current = notice;
    if (notice === null) return;
    AccessibilityInfo.announceForAccessibility(
      notice === "needsTrust"
        ? gt`Allow microphone access on the Mac`
        : notice === "denied"
          ? gt`Microphone access was denied`
          : notice === "stopped"
            ? gt`Phone microphone stopped`
            : gt`Another phone took the microphone`,
    );
  }, [notice, gt]);
  return <MirrorMicButton state={props.control.state} onPress={props.control.onPress} />;
}

function InputModeButton(props: {
  readonly control: MirrorInputModeToggle;
  readonly floating?: boolean;
}) {
  const gt = useGT();
  const trackpad = props.control.mode === "touchpad";
  return (
    <RoundButton
      label={trackpad ? gt`Switch to Direct Touch` : gt`Switch to Trackpad`}
      icon={
        trackpad
          ? { ios: "computermouse", android: "mouse" }
          : { ios: "hand.point.up.left", android: "touch_app" }
      }
      onPress={() => props.control.onSelect(trackpad ? "directTouch" : "touchpad")}
      disabled={props.control.disabled}
      active={trackpad}
      floating={props.floating === true}
    />
  );
}

function RoundButton(props: {
  readonly buttonRef?: Ref<ElementRef<typeof Pressable>>;
  readonly label: string;
  /** The current choice the button opens, read after its name. */
  readonly value?: string;
  readonly icon: AppSymbolName;
  readonly onPress: () => void;
  readonly disabled?: boolean;
  readonly active?: boolean;
  /** Whether the surface it opens is showing; omitted when it opens none. */
  readonly expanded?: boolean;
  readonly destructive?: boolean;
  readonly floating?: boolean;
}) {
  // A press shrinks the circle to the token's 0.96 over 120 ms with an
  // ease-out, only when the platform has not asked for reduced motion: then
  // the press only deepens the tint and never moves the button.
  const reduceMotion = useReduceMotion();
  const [scale] = useState(() => new Animated.Value(1));
  // A resize that unmounts the chrome must not keep animating a dead value.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- stops the press animation with the unmounted chrome
  useEffect(() => () => scale.stopAnimation(), [scale]);
  const shrinkTo = (toValue: number) => {
    if (props.disabled === true || reduceMotion === true) return;
    scale.stopAnimation();
    Animated.timing(scale, {
      toValue,
      duration: PRESS_DURATION_MS,
      easing: Easing.out(Easing.quad),
      useNativeDriver: true,
    }).start();
  };
  return (
    <AnimatedPressable
      ref={props.buttonRef}
      accessibilityRole="button"
      accessibilityLabel={props.label}
      accessibilityValue={props.value === undefined ? undefined : { text: props.value }}
      accessibilityState={{
        disabled: props.disabled === true,
        selected: props.active === true,
        ...(props.expanded === undefined ? {} : { expanded: props.expanded }),
      }}
      disabled={props.disabled}
      onPress={props.onPress}
      onPressIn={() => shrinkTo(PRESS_SCALE)}
      onPressOut={() => shrinkTo(1)}
      style={{ transform: [{ scale }] }}
      className={[
        ROUND_BUTTON,
        props.floating ? "" : "bg-[#222326]",
        // M3 Expressive selected shape: the circle morphs to a squircle.
        props.active ? `rounded-2xl ${ACTIVE_FILL}` : "",
        // Secondary-destructive tonal rose; a press deepens it, never to red.
        props.destructive ? "bg-[#FF6961]/[0.16] active:bg-[#FF6961]/[0.28]" : "",
        // The 2 pt focus ring for hardware keyboards and switch control.
        "focus:border-2 focus:border-[#0A84FF]",
        // Disabled washes to 0.38 with no press feedback at all.
        props.disabled ? "opacity-[0.38]" : "active:rounded-2xl active:opacity-70",
      ].join(" ")}
    >
      <HiddenIcon>
        <SymbolView
          name={props.icon}
          size={ROUND_ICON_SIZE}
          tintColorClassName={
            props.disabled
              ? DISABLED_ICON_TINT
              : props.destructive
                ? DESTRUCTIVE_ICON_TINT
                : props.active
                  ? "accent-primary-foreground"
                  : props.floating
                    ? CHROME_TITLE_TINT
                    : CHROME_BODY_TINT
          }
        />
      </HiddenIcon>
    </AnimatedPressable>
  );
}

function DisplayButton(
  props: MirrorChromeActions & {
    readonly iconOnly: boolean;
    /** The bar has room for a readable name; false keeps icon and chevron. */
    readonly nameVisible?: boolean;
    readonly floating?: boolean;
  },
) {
  const gt = useGT();
  if (props.iconOnly) {
    return (
      <RoundButton
        buttonRef={props.displayButtonRef}
        label={gt`Open display options`}
        value={props.displayName}
        icon="desktopcomputer"
        onPress={props.onOpenDisplay}
        disabled={props.displayDisabled}
        expanded={props.displayOpen === true}
        floating={props.floating === true}
      />
    );
  }
  return (
    <Pressable
      ref={props.displayButtonRef}
      accessibilityRole="button"
      accessibilityLabel={gt`Open display options`}
      accessibilityValue={{ text: props.displayName }}
      accessibilityState={{
        disabled: props.displayDisabled,
        expanded: props.displayOpen === true,
      }}
      disabled={props.displayDisabled}
      onPress={props.onOpenDisplay}
      className={[
        HIT_TARGET,
        "h-11 shrink flex-row items-center gap-1.5 rounded-full px-2",
        props.displayDisabled ? "opacity-[0.38]" : "active:bg-[#1F2024]",
      ].join(" ")}
    >
      <HiddenIcon>
        <View className="size-7 items-center justify-center rounded-full bg-[#282A2E]">
          <SymbolView name="desktopcomputer" size={16} tintColorClassName={CHROME_BODY_TINT} />
        </View>
      </HiddenIcon>
      {/* The name gives way first: `min-w-0` lets a long name or large type
          shrink inside the measured room instead of pushing the buttons. */}
      {props.nameVisible === true ? (
        <AppText
          numberOfLines={1}
          ellipsizeMode="middle"
          className={`max-w-[240px] min-w-0 shrink text-[15px] font-t3-medium ${CHROME_TITLE_TEXT}`}
        >
          {props.displayName}
        </AppText>
      ) : null}
      <HiddenIcon>
        <SymbolView name="chevron.down" size={12} tintColorClassName={CHROME_BODY_TINT} />
      </HiddenIcon>
    </Pressable>
  );
}

export function MirrorTopBar(
  props: MirrorChromeActions & {
    readonly rect: MirrorRect;
    readonly keyboard: MirrorKeyboardControl | null;
    readonly inputMode?: MirrorInputModeToggle | null;
  },
) {
  const gt = useGT();
  const slots =
    3 +
    (props.microphone ? 1 : 0) +
    (props.inputMode ? 1 : 0) +
    (props.helpVisible ? 1 : 0) +
    (props.keyboard ? 1 : 0);
  const scroll = Platform.OS === "android" && galaxyTopBarSlots(props.rect.width) < slots;
  // The round targets sharing the row: Disconnect, the optional four and More.
  const roundTargets =
    1 +
    (props.microphone ? 1 : 0) +
    (props.inputMode ? 1 : 0) +
    (props.keyboard !== null ? 1 : 0) +
    (props.helpVisible ? 1 : 0) +
    1;
  const nameVisible =
    Platform.OS === "ios" &&
    topBarNameRoom({
      width: props.rect.width,
      roundTargets,
      round: BAR_ROUND,
      inset: BAR_EDGE,
    }) >= MIRROR_BAR_NAME_MIN;
  const row = `flex-row items-center gap-1 ${BAR_INSET}`;
  const buttons = (
    <>
      <RoundButton
        label={gt`Disconnect`}
        icon={{ ios: "xmark", android: "close" }}
        onPress={props.onDisconnect}
        destructive
      />
      <DisplayButton {...props} iconOnly={Platform.OS === "android"} nameVisible={nameVisible} />
      <View pointerEvents="none" className="flex-1" />
      {props.microphone ? <SessionMicControl control={props.microphone} /> : null}
      {props.inputMode ? <InputModeButton control={props.inputMode} /> : null}
      {props.keyboard !== null ? (
        <RoundButton
          label={props.keyboard.checked ? gt`Hide keyboard` : gt`Show keyboard`}
          icon={
            props.keyboard.checked
              ? { ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }
              : { ios: "keyboard", android: "keyboard" }
          }
          onPress={props.keyboard.onToggle}
          disabled={props.keyboard.disabled}
          active={props.keyboard.checked}
        />
      ) : null}
      {props.helpVisible ? (
        <RoundButton
          buttonRef={props.helpButtonRef}
          label={gt`Gestures and help`}
          icon={"questionmark.bubble"}
          onPress={props.onHelp}
          expanded={props.helpOpen === true}
        />
      ) : null}
      <RoundButton
        buttonRef={props.overflowButtonRef}
        label={gt`More options`}
        icon={"ellipsis"}
        onPress={props.onOverflow}
        expanded={props.overflowOpen === true}
      />
    </>
  );
  return (
    <View
      testID="mirror-chrome"
      pointerEvents={scroll ? "auto" : "box-none"}
      accessibilityRole="toolbar"
      accessibilityLabel={gt`Mirror controls`}
      style={{
        position: "absolute",
        left: props.rect.x,
        top: props.rect.y,
        width: props.rect.width,
        height: props.rect.height,
      }}
      className={scroll ? undefined : row}
    >
      {scroll ? (
        <ScrollView horizontal keyboardShouldPersistTaps="always">
          <View className={row}>{buttons}</View>
        </ScrollView>
      ) : (
        buttons
      )}
    </View>
  );
}

const FLOATING_GROUP_GAP = 2 * DUO_RAIL_GAP;
const FLOATING_GROUP_HEIGHT = DUO_RAIL_BUTTON_SIZE + 2 * DUO_RAIL_GAP;

export function floatingDuoWidth(options: {
  readonly inputMode: boolean;
  readonly help: boolean;
  readonly keyboard: boolean;
  readonly microphone?: boolean;
  readonly handle?: boolean;
}) {
  const middleCount =
    2 +
    (options.microphone ? 1 : 0) +
    (options.inputMode ? 1 : 0) +
    (options.help ? 1 : 0) +
    (options.handle ? 1 : 0);
  const middleWidth = middleCount * (DUO_RAIL_BUTTON_SIZE + DUO_RAIL_GAP) + DUO_RAIL_GAP;
  return middleWidth + (options.keyboard ? 2 : 1) * (FLOATING_GROUP_HEIGHT + FLOATING_GROUP_GAP);
}

function FloatingDuoGroup(props: { readonly children: ReactNode; readonly side: boolean }) {
  return (
    <GlassSurface
      chrome="none"
      tintColor="rgba(20, 21, 23, 0.68)"
      fallbackColor="rgba(20, 21, 23, 0.76)"
      style={{
        flexDirection: props.side ? "column" : "row",
        alignItems: "center",
        gap: DUO_RAIL_GAP,
        padding: DUO_RAIL_GAP,
        borderRadius: FLOATING_GROUP_HEIGHT / 2,
      }}
    >
      {props.children}
    </GlassSurface>
  );
}

const AnimatedToolbar = Animated.createAnimatedComponent(View);

function FloatingDuoToolbar(props: {
  readonly panel: MirrorRect;
  readonly side: boolean;
  readonly onDockChange: ((side: boolean) => void) | undefined;
  readonly disconnect: ReactNode;
  readonly children: ReactNode;
  readonly keyboard: ReactNode;
}) {
  const gt = useGT();
  const { panel, side, onDockChange } = props;
  const [translateX] = useState(() => new Animated.Value(0));
  const [translateY] = useState(() => new Animated.Value(0));
  const drag = useRef<{ x: number; y: number; moved: boolean } | null>(null);
  const reset = () => {
    drag.current = null;
    translateX.setValue(0);
    translateY.setValue(0);
  };
  return (
    <AnimatedToolbar
      testID="mirror-chrome"
      accessibilityRole="toolbar"
      accessibilityLabel={gt`Mirror controls`}
      collapsable={false}
      style={{
        position: "absolute",
        left: panel.x,
        top: panel.y,
        width: panel.width,
        height: panel.height,
        flexDirection: side ? "column" : "row",
        alignItems: "center",
        gap: FLOATING_GROUP_GAP,
        transform: [{ translateX }, { translateY }],
      }}
    >
      <FloatingDuoGroup side={side}>{props.disconnect}</FloatingDuoGroup>
      <FloatingDuoGroup side={side}>
        {props.children}
        {onDockChange ? (
          <View
            testID="mirror-dock-handle"
            accessible
            accessibilityRole="button"
            accessibilityLabel={
              side ? gt`Move controls to the bottom` : gt`Move controls to the right`
            }
            onAccessibilityTap={() => onDockChange(!side)}
            className="size-11 items-center justify-center rounded-full focus:border-2 focus:border-[#0A84FF] android:size-12"
            onStartShouldSetResponder={() => true}
            onResponderTerminationRequest={() => false}
            onResponderGrant={({ nativeEvent }) => {
              drag.current = { x: nativeEvent.pageX, y: nativeEvent.pageY, moved: false };
            }}
            onResponderStart={({ nativeEvent }) => {
              if (nativeEvent.touches.length > 1) reset();
            }}
            onResponderMove={({ nativeEvent }) => {
              const start = drag.current;
              if (!start) return;
              const dx = nativeEvent.pageX - start.x;
              const dy = nativeEvent.pageY - start.y;
              if (!start.moved && Math.hypot(dx, dy) < 8) return;
              start.moved = true;
              translateX.setValue(dx);
              translateY.setValue(dy);
            }}
            onResponderTerminate={reset}
            onResponderRelease={({ nativeEvent }) => {
              const start = drag.current;
              reset();
              if (!start) return;
              const dx = nativeEvent.pageX - start.x;
              const dy = nativeEvent.pageY - start.y;
              const tap = !start.moved && Math.hypot(dx, dy) < 8;
              const towardDock = side ? dy - dx : dx - dy;
              if (tap || towardDock >= DUO_RAIL_BUTTON_SIZE) onDockChange(!side);
            }}
          >
            <HiddenIcon>
              <SymbolView
                name={{ ios: "arrow.up.and.down.and.arrow.left.and.right", android: "touch_app" }}
                size={ROUND_ICON_SIZE}
                tintColorClassName={CHROME_BODY_TINT}
              />
            </HiddenIcon>
          </View>
        ) : null}
      </FloatingDuoGroup>
      {props.keyboard !== null ? (
        <FloatingDuoGroup side={side}>{props.keyboard}</FloatingDuoGroup>
      ) : null}
    </AnimatedToolbar>
  );
}

export function MirrorDuoRail(
  props: MirrorChromeActions & {
    /** The shared resolution: panel, viewport, scroller, first and footer. */
    readonly layout: DuoRailLayout;
    readonly floating?: boolean;
    readonly floatingSide?: boolean;
    readonly onDockChange?: (side: boolean) => void;
    readonly keyboard: MirrorKeyboardControl | null;
    readonly inputMode?: MirrorInputModeToggle | null;
    /** How far the column is scrolled, so menus anchor to what is drawn. */
    readonly onScrollOffset?: (offset: number) => void;
  },
) {
  const gt = useGT();
  const onScrollOffset = props.onScrollOffset;
  const keyboard = props.keyboard;
  const layout = props.layout;
  const floating = props.floating === true;
  const keyboardButton =
    keyboard === null ? null : (
      <RoundButton
        floating={floating}
        label={
          keyboard.keysOnly === true
            ? gt`Close keys`
            : keyboard.checked
              ? gt`Hide keyboard`
              : gt`Show keyboard`
        }
        icon={
          keyboard.keysOnly === true
            ? { ios: "xmark", android: "close" }
            : keyboard.checked
              ? { ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }
              : { ios: "keyboard", android: "keyboard" }
        }
        onPress={keyboard.onToggle}
        disabled={keyboard.disabled}
        active={keyboard.checked}
      />
    );
  const disconnectButton = (
    <RoundButton
      floating={floating}
      label={gt`Disconnect`}
      icon={{ ios: "xmark", android: "close" }}
      onPress={props.onDisconnect}
      destructive
    />
  );
  const middleButtons = (
    <>
      <DisplayButton {...props} iconOnly />
      {props.microphone ? <SessionMicControl control={props.microphone} /> : null}
      {props.inputMode ? <InputModeButton control={props.inputMode} floating={floating} /> : null}
      {props.helpVisible ? (
        <RoundButton
          floating={floating}
          buttonRef={props.helpButtonRef}
          label={gt`Gestures and help`}
          icon={"questionmark.bubble"}
          onPress={props.onHelp}
          expanded={props.helpOpen === true}
        />
      ) : null}
      <RoundButton
        floating={floating}
        buttonRef={props.overflowButtonRef}
        label={gt`More options`}
        icon={"ellipsis"}
        onPress={props.onOverflow}
        expanded={props.overflowOpen === true}
      />
    </>
  );
  if (floating) {
    return (
      <FloatingDuoToolbar
        key={props.onDockChange ? "dockable" : "fixed"}
        panel={layout.panel}
        side={props.floatingSide === true}
        onDockChange={props.onDockChange}
        disconnect={disconnectButton}
        keyboard={keyboardButton}
      >
        {middleButtons}
      </FloatingDuoToolbar>
    );
  }
  const divider = (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      className="self-center bg-border"
      style={{
        width: DUO_RAIL_DIVIDER_WIDTH,
        height: DUO_RAIL_DIVIDER_HEIGHT,
        // The line overlays the gap: it never consumes layout space.
        marginTop: -DUO_RAIL_DIVIDER_HEIGHT / 2,
        marginBottom: -DUO_RAIL_DIVIDER_HEIGHT / 2,
      }}
    />
  );
  // The same shell every other Duo screen draws: the panel, the confirmed lane
  // and the pinned foot come from the shared resolution, not from Mirror.
  return (
    <DuoRailSurface
      layout={props.layout}
      testID="mirror-chrome"
      accessibilityLabel={gt`Mirror controls`}
      bottom={keyboardButton}
      bottomTestID="mirror-rail-bottom"
      {...(onScrollOffset ? { onScrollOffset } : {})}
    >
      {disconnectButton}
      {divider}
      {middleButtons}
    </DuoRailSurface>
  );
}

/**
 * Bottom-right Keyboard; bottom-left Clipboard only when a native
 * clipboard-send capability exists (a rect alone is not a capability).
 */
export function MirrorCornerButtons(props: {
  readonly keyboardRect: MirrorRect | null;
  readonly clipboardRect: MirrorRect | null;
  readonly keyboard: MirrorKeyboardControl | null;
  /** The native clipboard-send action; absent draws no Clipboard button. */
  readonly onClipboard?: () => void;
}) {
  const gt = useGT();
  const clipboardRect = props.clipboardRect;
  const onClipboard = props.onClipboard;
  const keyboardRect = props.keyboardRect;
  const keyboard = props.keyboard;
  if (
    (keyboardRect === null || keyboard === null) &&
    (clipboardRect === null || onClipboard === undefined)
  ) {
    return null;
  }
  return (
    <>
      {clipboardRect !== null && onClipboard !== undefined ? (
        <View
          style={{
            position: "absolute",
            left: clipboardRect.x,
            top: clipboardRect.y,
            width: clipboardRect.width,
            height: clipboardRect.height,
          }}
        >
          <RoundButton
            label={gt`Send clipboard`}
            icon={{ ios: "doc.on.clipboard", android: "content_paste" }}
            onPress={onClipboard}
          />
        </View>
      ) : null}
      {keyboardRect !== null && keyboard !== null ? (
        <View
          style={{
            position: "absolute",
            left: keyboardRect.x,
            top: keyboardRect.y,
            width: keyboardRect.width,
            height: keyboardRect.height,
          }}
        >
          <RoundButton
            label={keyboard.checked ? gt`Hide keyboard` : gt`Show keyboard`}
            icon={
              keyboard.checked
                ? { ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }
                : { ios: "keyboard", android: "keyboard" }
            }
            onPress={keyboard.onToggle}
            disabled={keyboard.disabled}
            active={keyboard.checked}
          />
        </View>
      ) : null}
    </>
  );
}

/**
 * A full-window tap catcher for an open dropdown: it claims the touch so no
 * native view behind it sees a down/up/click, and dismisses the top-most level
 * on release. Hidden from the accessibility tree; the panel owns the reading
 * order.
 */
export function MirrorDismissLayer(props: {
  readonly onDismiss: () => void;
  readonly testID?: string;
}) {
  return (
    <View
      testID={props.testID}
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      // Claim the responder before any view underneath can.
      onStartShouldSetResponder={() => true}
      onResponderRelease={props.onDismiss}
      style={{ position: "absolute", left: 0, right: 0, top: 0, bottom: 0 }}
    />
  );
}

/**
 * One anchored menu panel: a dark M3 surface with an optional header. The
 * panel is accessibility-modal, so it owns the whole reading order while it is
 * open: the header's labeled Close and the VoiceOver escape gesture are the
 * ways out that never require choosing an action.
 */
export function MirrorMenuPanel(props: {
  readonly rect: MirrorRect & { readonly bottom?: number };
  readonly title?: string;
  readonly onBack?: () => void;
  /** The labeled close button; drawn in the header whenever it is given. */
  readonly onClose?: () => void;
  /** The accessibility escape gesture: pops a submenu before it closes. */
  readonly onEscape?: () => void;
  readonly children: ReactNode;
}) {
  const gt = useGT();
  return (
    <View
      accessibilityRole="menu"
      accessibilityLabel={props.title || gt`More options`}
      accessibilityViewIsModal
      onAccessibilityEscape={props.onEscape}
      style={{
        position: "absolute",
        left: props.rect.x,
        ...(props.rect.bottom === undefined
          ? { top: props.rect.y }
          : { bottom: props.rect.bottom }),
        width: props.rect.width,
        maxHeight: props.rect.height,
        elevation: 6,
      }}
      className="overflow-hidden rounded-2xl border border-white/[0.08] bg-[#1C1C1E] py-1"
    >
      {props.onBack !== undefined || props.onClose !== undefined ? (
        <View className="flex-row items-center">
          {props.onBack !== undefined ? (
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={gt`Back`}
              onPress={props.onBack}
              className="min-h-[48px] flex-1 flex-row items-center gap-2 pl-4 active:bg-white/10"
            >
              <HiddenIcon>
                <SymbolView name="chevron.left" size={16} tintColorClassName={CHROME_BODY_TINT} />
              </HiddenIcon>
              <AppText className={`shrink text-sm font-t3-bold ${CHROME_TITLE_TEXT}`}>
                {props.title}
              </AppText>
            </Pressable>
          ) : (
            <AppText className={`flex-1 pl-4 text-[16px] font-t3-bold ${CHROME_TITLE_TEXT}`}>
              {props.title}
            </AppText>
          )}
          {props.onClose !== undefined ? (
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={gt`Close`}
              onPress={props.onClose}
              className="min-h-[48px] min-w-[48px] items-center justify-center active:bg-white/10"
            >
              <HiddenIcon>
                <SymbolView name="xmark" size={16} tintColorClassName={CHROME_BODY_TINT} />
              </HiddenIcon>
            </Pressable>
          ) : null}
        </View>
      ) : null}
      {/* The panel is bounded, so its rows scroll: every action stays
          reachable at any height. flexGrow 0 keeps a short page hugging its
          rows instead of stretching to the bound and leaving empty space. */}
      <ScrollView
        bounces={false}
        showsVerticalScrollIndicator
        style={{ flexShrink: 1, flexGrow: 0 }}
        contentContainerStyle={{ paddingBottom: 4 }}
      >
        {props.children}
      </ScrollView>
    </View>
  );
}

/** One menu row: leading icon, wrapping title, trailing value/check/chevron. */
export function MirrorMenuRow(props: {
  readonly icon: AppSymbolName;
  readonly title: string;
  readonly value?: string;
  readonly checked?: boolean;
  /** Navigates to a submenu page in place; other chevron rows open a surface. */
  readonly submenu?: boolean;
  readonly chevron?: boolean;
  readonly disabled?: boolean;
  readonly destructive?: boolean;
  /** Lifts an action off the platter with the graphite fill that spans the menu. */
  readonly filled?: boolean;
  readonly onPress: () => void;
}) {
  const gt = useGT();
  return (
    <Pressable
      accessibilityRole="menuitem"
      accessibilityLabel={props.title}
      accessibilityValue={props.value ? { text: props.value } : undefined}
      accessibilityHint={props.submenu === true ? gt`Opens submenu` : undefined}
      accessibilityState={{ disabled: props.disabled === true, checked: props.checked }}
      disabled={props.disabled}
      onPress={props.onPress}
      className={[
        "min-h-[48px] flex-row items-center gap-3 px-4 py-1",
        // The row fill spans the menu width; the platter stays the darker base.
        props.filled === true ? "bg-[#2C2C2E]" : "",
        // The selected radio/toggle row carries its subtle tonal fill.
        props.checked === true ? "bg-[#232B3D] rounded-xl" : "",
        props.disabled ? (props.value ? "" : "opacity-[0.38]") : "active:bg-white/10",
      ].join(" ")}
    >
      <HiddenIcon>
        <SymbolView
          name={props.icon}
          size={MENU_ICON_SIZE}
          tintColorClassName={props.destructive ? DESTRUCTIVE_ICON_TINT : CHROME_BODY_TINT}
        />
      </HiddenIcon>
      <AppText
        className={`shrink flex-1 text-[15px] font-t3-medium ${CHROME_TITLE_TEXT} ${props.disabled && props.value ? "opacity-[0.38]" : ""}`}
      >
        {props.title}
      </AppText>
      {props.value ? (
        // No line cap: at accessibility type sizes the value wraps and the row
        // grows instead of clipping it.
        <AppText className={`max-w-[40%] shrink text-sm ${CHROME_BODY_TEXT}`}>
          {props.value}
        </AppText>
      ) : null}
      {props.checked === true ? (
        <HiddenIcon>
          <SymbolView name="checkmark" size={16} tintColorClassName={CHROME_TITLE_TINT} />
        </HiddenIcon>
      ) : null}
      {props.chevron === true ? (
        <HiddenIcon>
          <SymbolView name="chevron.right" size={14} tintColorClassName={CHROME_BODY_TINT} />
        </HiddenIcon>
      ) : null}
    </Pressable>
  );
}

export type MirrorMenuChoice<T extends string | number> = {
  readonly value: T;
  readonly label: string;
  readonly disabled?: boolean;
};

/**
 * A root menu row that sets its value in place: the title over a pill of
 * choices, so Input or Frame rate is one tap with no submenu. The
 * same pill on Galaxy and iPhone; only the selected fill follows the platform.
 */
export function MirrorMenuChoiceRow<T extends string | number>(props: {
  readonly icon: AppSymbolName;
  readonly title: string;
  readonly choices: readonly MirrorMenuChoice<T>[];
  readonly columns?: number;
  readonly selected: T;
  readonly disabled?: boolean;
  readonly note?: string | null;
  readonly onSelect: (value: T) => void;
}) {
  const columns = props.columns ?? props.choices.length;
  const wraps = columns < props.choices.length;
  return (
    <View
      accessibilityRole="radiogroup"
      accessibilityLabel={props.title}
      className="gap-2 px-4 py-2"
    >
      {/* The disabled wash dims the control, never the reason it cannot act. */}
      <View className={["gap-2", props.disabled ? "opacity-[0.38]" : ""].join(" ")}>
        <View className="flex-row items-center gap-3">
          <HiddenIcon>
            <SymbolView
              name={props.icon}
              size={MENU_ICON_SIZE}
              tintColorClassName={CHROME_BODY_TINT}
            />
          </HiddenIcon>
          <AppText className={`shrink flex-1 text-[15px] font-t3-medium ${CHROME_TITLE_TEXT}`}>
            {props.title}
          </AppText>
        </View>
        <View
          className={
            wraps
              ? "flex-row flex-wrap gap-1 rounded-3xl bg-white/[0.06] p-1"
              : "flex-row gap-1 rounded-full bg-white/[0.06] p-1"
          }
        >
          {props.choices.map((choice) => {
            const on = choice.value === props.selected;
            const disabled = props.disabled === true || choice.disabled === true;
            return (
              <Pressable
                key={String(choice.value)}
                accessibilityRole="radio"
                accessibilityLabel={choice.label}
                accessibilityState={{ disabled, checked: on }}
                disabled={disabled}
                onPress={() => {
                  if (!disabled && !on) props.onSelect(choice.value);
                }}
                className={[
                  "min-h-[44px] items-center justify-center rounded-full px-2 py-1 android:min-h-[48px]",
                  !wraps
                    ? "flex-1"
                    : columns === 1
                      ? "basis-full"
                      : columns === 2
                        ? "basis-[45%] grow"
                        : "basis-[30%] grow",
                  on ? CHOICE_SELECTED_FILL : disabled ? "" : "active:bg-white/10",
                  choice.disabled && !props.disabled ? "opacity-[0.38]" : "",
                ].join(" ")}
              >
                <AppText
                  className={[
                    "text-center text-[13px] font-t3-medium",
                    on ? "text-white" : CHROME_BODY_TEXT,
                  ].join(" ")}
                >
                  {choice.label}
                </AppText>
              </Pressable>
            );
          })}
        </View>
      </View>
      {props.note ? (
        <AppText className={`text-xs ${CHROME_BODY_TEXT}`}>{props.note}</AppText>
      ) : null}
    </View>
  );
}

/** One help row's line box: text-sm plus the 2 pt vertical padding. */
const HELP_ROW_HEIGHT = 24;
/** The panel's p-3 padding on each edge. */
const HELP_PANEL_PADDING = 12;
/** The gap-1 between the header and the rows. */
const HELP_GAP = 4;
/** The Close target's minimum square, so it is always tappable. */
const HELP_HEADER_TARGET = 44;

/**
 * The panel's floor at a font scale: the header with its Close target, and
 * one readable gesture row under it. The text scales with the system font,
 * so the floor does too (capped at the platform's 3x ceiling).
 */
export function helpPanelMinimums(fontScale: number) {
  const scale = Math.min(3, Math.max(1, fontScale));
  const header = Math.max(HELP_HEADER_TARGET, Math.round(20 * scale));
  const row = Math.round(HELP_ROW_HEIGHT * scale);
  // The header plus one full gesture row; the header alone keeps Close reachable.
  return { readable: HELP_PANEL_PADDING * 2 + header + HELP_GAP + row };
}

/** The anchored gesture cheat sheet, opened by `?` (left of the Duo rail). */
export function MirrorHelpPopover(props: {
  readonly anchor: MirrorRect;
  readonly mode: "directTouch" | "touchpad";
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  /** The IME-safe bottom: the sheet never extends behind the keyboard. */
  readonly bottomBound?: number;
  /** The IME is up: a panel with no room asks for it to drop first. */
  readonly imeVisible?: boolean;
  /** Drops the IME through the live control grant, once per cramped opening. */
  readonly onDismissIme?: () => void;
  /** The system font scale, so the floor keeps one readable row at any size. */
  readonly fontScale?: number;
  readonly onClose: () => void;
}) {
  const gt = useGT();
  const width = Math.min(
    272,
    Math.max(0, props.window.width - props.safeArea.left - props.safeArea.right - 16),
  );
  const height = 232;
  const left = Math.max(
    props.safeArea.left + 8,
    Math.min(
      props.anchor.x + props.anchor.width - width,
      props.window.width - props.safeArea.right - 8 - width,
    ),
  );
  const below = props.anchor.y + props.anchor.height + 6;
  const bottom = Math.min(
    props.window.height - props.safeArea.bottom,
    props.bottomBound ?? Number.POSITIVE_INFINITY,
  );
  const topLimit = props.safeArea.top + 8;
  const windowBottom = props.window.height - props.safeArea.bottom;
  const roomBelow = Math.max(0, bottom - 8 - below);
  const roomAbove = Math.max(0, props.anchor.y - 6 - topLimit);
  // Below the trigger when it is roomy enough, otherwise above it when that
  // side is roomier: the sheet never collapses into the IME.
  const belowFirst = roomBelow >= Math.min(height, 160) || roomBelow >= roomAbove;
  const room = belowFirst ? roomBelow : roomAbove;
  const minimums = helpPanelMinimums(props.fontScale ?? 1);
  const windowRoom = Math.max(0, windowBottom - topLimit);
  // Never below the header plus one readable row, even in a tiny pane: the
  // rows scroll while Close stays outside the scroller and reachable.
  const panelHeight = Math.max(Math.min(minimums.readable, windowRoom), Math.min(height, room));
  const top = belowFirst
    ? Math.min(below, Math.max(topLimit, windowBottom - panelHeight))
    : Math.max(topLimit, props.anchor.y - 6 - panelHeight);
  // A cramped pane with the IME up drops the IME once instead of drawing a
  // sliver: the layout recomputes when it hides and the panel presents full.
  const cramped = room < minimums.readable;
  const imeDismissalAsked = useRef(false);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- hiding the IME is an imperative native action, not state
  useEffect(() => {
    if (!cramped || props.imeVisible !== true) {
      imeDismissalAsked.current = false;
      return;
    }
    if (imeDismissalAsked.current) return;
    imeDismissalAsked.current = true;
    // oxlint-disable-next-line react/exhaustive-effect-dependencies -- onDismissIme is fresh each render and the once-guard makes re-asking pointless
    props.onDismissIme?.();
  }, [cramped, props.imeVisible, props.onDismissIme]);
  const rows = [
    ...(props.mode === "touchpad"
      ? [gt`Slide = move the Mac pointer`, gt`Tap = click`]
      : [gt`Tap = click where you point`, gt`Hold & drag = drag`]),
    gt`2-finger drag = scroll`,
    gt`2-finger tap = right-click`,
    gt`Pinch = local zoom (Fit resets)`,
  ];
  return (
    <>
      <MirrorDismissLayer testID="mirror-help-scrim" onDismiss={props.onClose} />
      <View
        testID="mirror-help"
        accessibilityViewIsModal
        // VoiceOver's escape gesture dismisses the sheet like the scrim does;
        // the Close button is the explicit, always-visible way out.
        onAccessibilityEscape={props.onClose}
        style={{ position: "absolute", left, top, width, maxHeight: panelHeight }}
        className="gap-1 rounded-2xl border border-white/[0.08] bg-[#1C1D20] p-3"
      >
        <View className="flex-row items-center justify-between gap-2">
          <AppText
            accessibilityRole="header"
            numberOfLines={1}
            adjustsFontSizeToFit
            className="shrink text-sm font-t3-bold text-[#F5F5F5]"
          >
            {props.mode === "touchpad" ? gt`Trackpad gestures` : gt`Direct Touch gestures`}
          </AppText>
          <Pressable
            accessibilityRole="button"
            accessibilityLabel={gt`Close help`}
            onPress={props.onClose}
            className={`items-center justify-center rounded-full active:bg-white/10 focus:border-2 focus:border-[#0A84FF] ${HIT_TARGET}`}
          >
            <HiddenIcon>
              <SymbolView
                name={{ ios: "xmark", android: "close" }}
                size={MENU_ICON_SIZE}
                tintColorClassName="accent-[#BFC1C7]"
              />
            </HiddenIcon>
          </Pressable>
        </View>
        {/* The rows scroll, and the native indicator says so, when the panel
            is at its floor: the last row stays reachable, never clipped. */}
        <ScrollView bounces={false} showsVerticalScrollIndicator style={{ flexShrink: 1 }}>
          {rows.map((row) => (
            <AppText key={row} accessible className="py-0.5 text-sm text-[#BFC1C7]">
              {row}
            </AppText>
          ))}
        </ScrollView>
      </View>
    </>
  );
}

/**
 * The single-row key accessory strip: special keys scroll sideways (never a
 * second row, never an orphan return) and the hide button stays pinned right.
 */
export function MirrorKeyStrip(props: {
  readonly rect: MirrorRect;
  readonly disabled: boolean;
  /** One HID key with the latched modifier bits the key event schema carries. */
  readonly onPress: (
    usage: number,
    modifiers: MirrorModifierBits,
    repeat?: AbortSignal,
  ) => Promise<string | null> | void;
  /** Absent on the Duo, where the rail's own Keyboard closes the row. */
  readonly onHide?: (() => void) | undefined;
  readonly hideLabel?: string;
  readonly hideIcon?: AppSymbolName;
  /** Only when a text sender exists; absent leaves paste disabled. */
  readonly onPasteText?: ((text: string) => void) | undefined;
  /** A screen reader keeps the key row one press at a time: no hold repeats. */
  readonly screenReader?: boolean;
}) {
  const gt = useGT();
  return (
    <View
      accessibilityRole="toolbar"
      accessibilityLabel={gt`Key row`}
      style={{
        position: "absolute",
        left: props.rect.x,
        top: props.rect.y,
        width: props.rect.width,
        height: props.rect.height,
      }}
      className="flex-row items-center gap-1 border-t border-white/[0.08] bg-[#141517] px-2"
    >
      {/* One command strip owns the single scrolling row: modifiers, the
          compact keys, F1-F12 and paste. The base-key map lives there, not
          here, so no key is drawn twice. */}
      <View className="flex-1">
        <MirrorCommandStrip
          disabled={props.disabled}
          onPress={props.onPress}
          onPasteText={props.onPasteText}
          screenReader={props.screenReader}
        />
      </View>
      {props.onHide !== undefined &&
      props.hideLabel !== undefined &&
      props.hideIcon !== undefined ? (
        <View className="shrink-0">
          <RoundButton label={props.hideLabel} icon={props.hideIcon} onPress={props.onHide} />
        </View>
      ) : null}
    </View>
  );
}
