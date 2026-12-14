/**
 * The Mirror chrome surfaces from the Neon rail spec §4: the slim top bar on
 * Galaxy/iPad, the bottom-corner round buttons, the Duo's 56 pt right rail and
 * the anchored help sheet. One grammar per device class, resolved by
 * `deriveMirrorChrome`; these components only draw the rects and report
 * presses, never decide placement.
 */

import { useGT } from "gt-react-native";
import type { ElementRef, ReactNode, Ref } from "react";
import { useState } from "react";
import { ActivityIndicator, Platform, Pressable, ScrollView, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import type { MirrorRect } from "./mirrorLayout.ts";
import { MIRROR_KEY_ROW, type MirrorKeyName } from "./mirrorKeys.ts";
import { useReduceMotion } from "./mirrorReduceMotion.ts";

/**
 * The app rem is 14 px, so rem-based utilities do not resolve to the spec's
 * pt values (size-11 is 38.5 px, not 44). Every chrome size below is an
 * explicit px value; only truly unitless utilities (flex-1) use rem names.
 * Round targets keep the 44 pt / 48 dp minimums from the spec §3.1.
 */
const TOUCH_MIN = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

/** Neon spec §6.1: chrome icon optical size — 22 dp Android, 18 pt iOS. */
const ROUND_ICON_SIZE = Platform.OS === "android" ? 22 : 18;

/** Neon spec §5.2: overflow row leading icon — 20 dp Android, 16 pt iOS. */
const MENU_ICON_SIZE = Platform.OS === "android" ? 20 : 16;

/** Always-dark chrome ink: pinned so the light theme stays legible. */
const CHROME_TEXT = "text-[#F5F5F5]";
const CHROME_MUTED_TEXT = "text-[#838383]";
const CHROME_MUTED_TINT = "accent-[#838383]";
const CHROME_CHECK_TINT = "accent-[#4B7CF3]";
const CHROME_FOCUS_RING = "#346BF1";

/** Neon spec §6.1: secondary-destructive X icon — rose tint, never solid red. */
const DESTRUCTIVE_ICON_TINT = Platform.OS === "ios" ? "accent-[#FF6961]" : "accent-[#FF8A8D]";

/** Neon spec §6.2: active toggle fill — M3 tonal blue Android, iOS blue. */
const ACTIVE_FILL = Platform.OS === "ios" ? "bg-[#0A84FF]" : "bg-[#346BF1]";
const ACTIVE_ICON_TINT = "accent-[#FFFFFF]";

/** Neon spec §6.2: disabled icon past the 0.38 wash. */
const DISABLED_ICON_TINT = Platform.OS === "ios" ? "accent-[#8E8E93]" : "accent-[#818181]";

/** Neon spec §3.1: bar edge inset — 12 dp Android, 16 pt iPad. */
const BAR_INSET = Platform.OS === "ios" ? "px-[16px]" : "px-[12px]";

/**
 * Neon spec §6.1: the iOS glass recipe — explicit dark tint, fallback and
 * hairline so the chrome never follows the app theme into the light.
 */
const IOS_GLASS_TINT = "rgba(23,23,25,0.5)";
const IOS_GLASS_FALLBACK = "rgba(34,35,38,0.88)";
const IOS_GLASS_BORDER = "border-white/[0.12]";

/** Neon spec §6.2: the disabled tonal wash shared by every chrome surface. */
const DISABLED_WASH = "opacity-[0.38]";

export type MirrorChromeActions = {
  readonly displayButtonRef?: Ref<ElementRef<typeof Pressable>>;
  readonly displayName: string;
  readonly displayDisabled: boolean;
  readonly onOpenDisplay: () => void;
  readonly onDisconnect: () => void;
  readonly onHelp: () => void;
  readonly onOverflow: () => void;
  /** Persistent open-state styling for the anchored surfaces (default off). */
  readonly displayOpen?: boolean;
  readonly helpOpen?: boolean;
  readonly overflowOpen?: boolean;
  readonly helpVisible: boolean;
};

export type MirrorKeyboardControl = {
  readonly checked: boolean;
  readonly disabled: boolean;
  readonly onToggle: () => void;
};

function RoundButton(props: {
  readonly buttonRef?: Ref<ElementRef<typeof Pressable>>;
  readonly label: string;
  readonly icon: AppSymbolName;
  readonly onPress: () => void;
  readonly disabled?: boolean;
  readonly active?: boolean;
  /** The anchored surface this button opened: styled persistently while open. */
  readonly open?: boolean;
  readonly destructive?: boolean;
}) {
  // Unknown counts as reduced motion: no scale, morph or ripple animates
  // before the platform answers that motion is wanted.
  const reduceMotion = useReduceMotion();
  const animated = reduceMotion === false;
  const [focused, setFocused] = useState(false);
  const disabled = props.disabled === true;
  const highlighted = props.active === true || props.open === true;
  const icon = (
    <SymbolView
      name={props.icon}
      size={ROUND_ICON_SIZE}
      tintColorClassName={
        disabled
          ? DISABLED_ICON_TINT
          : props.destructive
            ? DESTRUCTIVE_ICON_TINT
            : highlighted
              ? ACTIVE_ICON_TINT
              : "accent-[#F5F5F5]"
      }
    />
  );
  // iOS draws the native glass/material circle; the tonal fills stay Android.
  if (Platform.OS === "ios") {
    return (
      <GlassSurface
        glassEffectStyle="regular"
        colorScheme="dark"
        tintColor={props.destructive ? "rgba(255,69,58,0.16)" : IOS_GLASS_TINT}
        fallbackColor={props.destructive ? "rgba(43,21,23,0.92)" : IOS_GLASS_FALLBACK}
        style={{ borderRadius: 24, width: 44, height: 44 }}
        className={`items-center justify-center bg-transparent ${IOS_GLASS_BORDER} ${focused ? "border-2 border-[#346BF1]" : ""}`}
      >
        <Pressable
          ref={props.buttonRef}
          accessibilityRole="button"
          accessibilityLabel={props.label}
          accessibilityState={{ disabled, selected: props.active === true }}
          disabled={disabled}
          onPress={props.onPress}
          onFocus={() => setFocused(true)}
          onBlur={() => setFocused(false)}
          // Stretch across the whole circle: the parent centers on the cross
          // axis, so without this the fill and touch area hug the icon.
          style={{ flex: 1, alignSelf: "stretch" }}
          className={[
            "flex-1 items-center justify-center self-stretch",
            highlighted ? `${ACTIVE_FILL} rounded-full` : "",
            disabled ? DISABLED_WASH : "active:opacity-70",
            disabled || !animated ? "" : "active:scale-[0.96]",
          ].join(" ")}
        >
          {icon}
        </Pressable>
      </GlassSurface>
    );
  }
  return (
    <Pressable
      ref={props.buttonRef}
      accessibilityRole="button"
      accessibilityLabel={props.label}
      accessibilityState={{ disabled, selected: props.active === true }}
      disabled={disabled}
      onPress={props.onPress}
      onFocus={() => setFocused(true)}
      onBlur={() => setFocused(false)}
      android_ripple={
        disabled || !animated ? undefined : { color: "rgba(255,255,255,0.12)", borderless: false }
      }
      style={
        focused
          ? { borderWidth: 2, borderColor: CHROME_FOCUS_RING, borderRadius: highlighted ? 16 : 24 }
          : undefined
      }
      className={[
        TOUCH_MIN,
        "h-[44px] w-[44px] items-center justify-center android:h-[48px] android:w-[48px]",
        // M3 Expressive selected shape: the circle morphs to a squircle.
        highlighted ? `rounded-[16px] ${ACTIVE_FILL}` : "rounded-full",
        // Secondary-destructive tonal rose; a press deepens it, never to red.
        !disabled && props.destructive ? "bg-[#2B1517] active:bg-[#421B1F]" : "",
        !disabled && !highlighted && !props.destructive ? "bg-[#222326]" : "",
        // Disabled washes to the tonal surface with no press feedback at all.
        disabled ? `bg-white/[0.06] ${DISABLED_WASH}` : "active:opacity-70",
        // Press feedback is instant by harness limitation, recorded here so a
        // future pass can time it: uniwind maps transition utilities to the
        // `transitionProperty` style key, which only react-native-web
        // consumes — RN 0.88 core has no transitionDuration, so there is no
        // 120 ms ease-out on iOS/Android. Reanimated 4.8 ships with the app,
        // but driving press scale/morph through shared values would change
        // this component's structure, so it stays deferred with the .ios
        // lane. Reduce motion keeps tint-only feedback either way.
        disabled || highlighted || !animated ? "" : "active:rounded-[16px]",
        disabled || !animated ? "" : "active:scale-[0.95]",
      ].join(" ")}
    >
      {icon}
    </Pressable>
  );
}

/** One row on Galaxy/iPad: X, Display title + picker, spacer, ?, overflow. */
export function MirrorTopBar(
  props: MirrorChromeActions & {
    readonly rect: MirrorRect;
    readonly keyboard: MirrorKeyboardControl | null;
  },
) {
  const gt = useGT();
  return (
    <View
      testID="mirror-chrome"
      style={{
        position: "absolute",
        left: props.rect.x,
        top: props.rect.y,
        width: props.rect.width,
        height: props.rect.height,
      }}
      className={`flex-row items-center gap-[4px] ${BAR_INSET}`}
    >
      <RoundButton
        label={gt`Disconnect`}
        icon={{ ios: "xmark", android: "close" }}
        onPress={props.onDisconnect}
        destructive
      />
      <Pressable
        ref={props.displayButtonRef}
        accessibilityRole="button"
        accessibilityLabel={gt`Open display options`}
        accessibilityState={{ expanded: props.displayOpen === true }}
        disabled={props.displayDisabled}
        onPress={props.onOpenDisplay}
        className={`h-[44px] shrink flex-row items-center gap-[6px] rounded-full px-[8px] android:h-[48px] ${
          props.displayOpen === true ? "bg-[#1F2024]" : "active:bg-[#1F2024]"
        }`}
      >
        {Platform.OS === "ios" ? (
          <GlassSurface
            glassEffectStyle="regular"
            colorScheme="dark"
            tintColor="rgba(255,255,255,0.12)"
            fallbackColor="rgba(255,255,255,0.12)"
            style={{ borderRadius: 14, width: 28, height: 28 }}
            className={`items-center justify-center bg-transparent ${IOS_GLASS_BORDER}`}
          >
            <SymbolView
              name="desktopcomputer"
              size={16}
              tintColorClassName="accent-[#F5F5F5]"
            />
          </GlassSurface>
        ) : (
          <View className="h-[28px] w-[28px] items-center justify-center rounded-full bg-[#282A2E]">
            <SymbolView
              name="desktopcomputer"
              size={16}
              tintColorClassName="accent-[#F5F5F5]"
            />
          </View>
        )}
        <AppText numberOfLines={1} className={`shrink text-[15px] font-t3-medium ${CHROME_TEXT}`}>
          {props.displayName}
        </AppText>
        <SymbolView name="chevron.down" size={12} tintColorClassName={CHROME_MUTED_TINT} />
      </Pressable>
      <View className="flex-1" />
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
          // The Android symbol map has no bare question mark (only the bubble
          // variant), so both platforms share it until that map gains one.
          label={gt`Gestures and help`}
          icon={"questionmark.bubble"}
          onPress={props.onHelp}
          open={props.helpOpen}
        />
      ) : null}
      <RoundButton
        label={gt`More options`}
        icon={"ellipsis"}
        onPress={props.onOverflow}
        open={props.overflowOpen}
      />
    </View>
  );
}

/** The Duo's right rail, top to bottom per spec §4.4. */
export function MirrorDuoRail(
  props: MirrorChromeActions & {
    readonly rect: MirrorRect;
    readonly keyboard: MirrorKeyboardControl | null;
  },
) {
  const gt = useGT();
  const divider = (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      className="h-px w-[24px] self-center bg-white/[0.12]"
    />
  );
  return (
    <GlassSurface
      testID="mirror-chrome"
      glassEffectStyle="regular"
      colorScheme="dark"
      tintColor="rgba(23,23,25,0.5)"
      fallbackColor="#1C1C1E"
      style={{
        position: "absolute",
        left: props.rect.x,
        top: props.rect.y,
        width: props.rect.width,
        maxHeight: props.rect.height,
        borderRadius: 28,
      }}
      className={`px-[6px] py-[6px] bg-transparent ${IOS_GLASS_BORDER}`}
    >
      {/* The capsule clamps to the rail budget above the strip; the stack
          scrolls inside it so cramped budgets clip nothing irreversibly. */}
      <ScrollView
        bounces={false}
        showsVerticalScrollIndicator={false}
        className="flex-1"
        contentContainerStyle={{ alignItems: "center", gap: 4 }}
      >
      <RoundButton
        label={gt`Disconnect`}
        icon={{ ios: "xmark", android: "close" }}
        onPress={props.onDisconnect}
        destructive
      />
      {divider}
      <RoundButton
        buttonRef={props.displayButtonRef}
        label={gt`Open display options`}
        icon="desktopcomputer"
        onPress={props.onOpenDisplay}
        disabled={props.displayDisabled}
        open={props.displayOpen}
      />
      <RoundButton
        label={gt`More options`}
        icon={"ellipsis"}
        onPress={props.onOverflow}
        open={props.overflowOpen}
      />
      {props.helpVisible ? (
        <RoundButton
          // The Android symbol map has no bare question mark (only the bubble
          // variant), so both platforms share it until that map gains one.
          label={gt`Gestures and help`}
          icon={"questionmark.bubble"}
          onPress={props.onHelp}
          open={props.helpOpen}
        />
      ) : null}
      {divider}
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
      </ScrollView>
    </GlassSurface>
  );
}

/** Bottom-right Keyboard; bottom-left Clipboard once the native path exists. */
export function MirrorCornerButtons(props: {
  readonly keyboardRect: MirrorRect | null;
  readonly clipboardRect: MirrorRect | null;
  readonly keyboard: MirrorKeyboardControl | null;
}) {
  const gt = useGT();
  if (props.keyboardRect === null && props.clipboardRect === null) return null;
  return (
    <>
      {props.clipboardRect !== null ? (
        <View
          style={{
            position: "absolute",
            left: props.clipboardRect.x,
            top: props.clipboardRect.y,
            width: props.clipboardRect.width,
            height: props.clipboardRect.height,
          }}
        >
          <RoundButton
            label={gt`Send clipboard`}
            icon={{ ios: "square.on.square", android: "content_paste" }}
            onPress={() => {}}
          />
        </View>
      ) : null}
      {props.keyboardRect !== null && props.keyboard !== null ? (
        <View
          style={{
            position: "absolute",
            left: props.keyboardRect.x,
            top: props.keyboardRect.y,
            width: props.keyboardRect.width,
            height: props.keyboardRect.height,
          }}
        >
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
        </View>
      ) : null}
    </>
  );
}

/** One anchored menu panel: a dark M3 surface with an optional back header. */
export function MirrorMenuPanel(props: {
  readonly rect: MirrorRect;
  readonly title?: string;
  readonly onBack?: () => void;
  readonly children: ReactNode;
}) {
  const gt = useGT();
  return (
    <View
      accessibilityRole="menu"
      accessibilityViewIsModal
      style={{
        position: "absolute",
        left: props.rect.x,
        top: props.rect.y,
        width: props.rect.width,
        maxHeight: props.rect.height,
        elevation: 6,
      }}
      className="overflow-hidden rounded-[20px] border border-white/[0.08] bg-[#1C1D20] py-[4px]"
    >
      {props.onBack ? (
        <Pressable
          accessibilityRole="button"
          accessibilityLabel={gt`Back`}
          onPress={props.onBack}
          className="min-h-[48px] flex-row items-center gap-[8px] px-[16px] active:bg-white/10"
        >
          <SymbolView name="chevron.left" size={16} tintColorClassName={CHROME_MUTED_TINT} />
          <AppText className={`text-[14px] font-t3-bold ${CHROME_TEXT}`}>{props.title}</AppText>
        </Pressable>
      ) : null}
      {/* Long menus (Quality, Spaces) scroll inside the bounded panel instead
          of clipping rows past the fixed height. */}
      <ScrollView
        bounces={false}
        showsVerticalScrollIndicator
        className="flex-1"
      >
        {props.children}
      </ScrollView>
    </View>
  );
}

/** One menu row: leading icon, one-line title, trailing value/check/chevron. */
export function MirrorMenuRow(props: {
  readonly icon: AppSymbolName;
  readonly title: string;
  readonly value?: string;
  readonly checked?: boolean;
  readonly chevron?: boolean;
  readonly disabled?: boolean;
  /** An in-flight change: the trailing slot shows a 16 pt spinner, no press. */
  readonly busy?: boolean;
  readonly destructive?: boolean;
  readonly onPress: () => void;
}) {
  const busy = props.busy === true;
  return (
    <Pressable
      accessibilityRole="menuitem"
      accessibilityLabel={props.title}
      accessibilityValue={props.value ? { text: props.value } : undefined}
      accessibilityState={{
        disabled: props.disabled === true,
        checked: props.checked,
        busy,
      }}
      disabled={props.disabled}
      onPress={busy ? undefined : props.onPress}
      className={[
        "min-h-[48px] flex-row items-center gap-[12px] px-[16px]",
        // The selected radio/toggle row carries its subtle tonal fill.
        props.checked === true ? "bg-[#232B3D] rounded-[12px]" : "",
        props.disabled ? DISABLED_WASH : "active:bg-white/10",
      ].join(" ")}
    >
      <SymbolView
        name={props.icon}
        size={MENU_ICON_SIZE}
        tintColorClassName={props.destructive ? "accent-[#FF8A8D]" : CHROME_MUTED_TINT}
      />
      <AppText
        numberOfLines={1}
        className={`shrink flex-1 text-[15px] font-t3-medium ${CHROME_TEXT}`}
      >
        {props.title}
      </AppText>
      {busy ? (
        <ActivityIndicator size={16} color="#4B7CF3" accessibilityLabel="Working" />
      ) : (
        <>
          {props.value ? (
            <AppText numberOfLines={1} className={`max-w-[40%] text-[14px] ${CHROME_MUTED_TEXT}`}>
              {props.value}
            </AppText>
          ) : null}
          {props.checked === true ? (
            <SymbolView name="checkmark" size={16} tintColorClassName={CHROME_CHECK_TINT} />
          ) : null}
          {props.chevron === true ? (
            <SymbolView name="chevron.right" size={14} tintColorClassName={CHROME_MUTED_TINT} />
          ) : null}
        </>
      )}
    </Pressable>
  );
}

/** The anchored gesture cheat sheet, opened by `?` (left of the Duo rail). */
export function MirrorHelpPopover(props: {
  readonly anchor: MirrorRect;
  /** Below the trigger on the bar grammars, left of it on the Duo rail. */
  readonly side?: "below" | "left";
  /** Leftmost the panel may start; the Duo passes the right screen's edge. */
  readonly leftBound?: number;
  readonly mode: "directTouch" | "touchpad";
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  readonly onClose: () => void;
}) {
  const gt = useGT();
  const side = props.side ?? "below";
  const panelWidth = Platform.OS === "android" ? 272 : 260;
  const leftBound = props.leftBound ?? props.safeArea.left + 8;
  const width =
    side === "left"
      ? Math.min(
          panelWidth,
          Math.max(0, props.anchor.x - 8 - leftBound),
          Math.max(0, props.window.width - props.safeArea.left - props.safeArea.right - 16),
        )
      : Math.min(
          panelWidth,
          Math.max(0, props.window.width - props.safeArea.left - props.safeArea.right - 16),
        );
  const height = 232;
  const windowRight = props.window.width - props.safeArea.right - 8;
  const windowBottom = props.window.height - props.safeArea.bottom - 8;
  const left =
    side === "left"
      ? Math.max(leftBound, Math.min(props.anchor.x - 8 - width, windowRight - width))
      : Math.max(
          leftBound,
          Math.min(props.anchor.x + props.anchor.width - width, windowRight - width),
        );
  const top =
    side === "left"
      ? Math.max(props.safeArea.top + 8, Math.min(props.anchor.y, windowBottom - height))
      : Math.max(
          props.safeArea.top + 8,
          Math.min(props.anchor.y + props.anchor.height + 6, windowBottom - height),
        );
  const rows =
    props.mode === "touchpad"
      ? [
          gt`Slide = move the Mac pointer`,
          gt`Tap = click`,
          gt`2-finger tap = right-click`,
          gt`2-finger drag = scroll`,
          gt`Pinch = local zoom (double-tap resets)`,
        ]
      : [
          gt`Tap = click where you point`,
          gt`Hold & drag = drag`,
          gt`2-finger tap = right-click`,
          gt`2-finger drag = scroll`,
          gt`Pinch = local zoom (double-tap resets)`,
        ];
  return (
    <>
      <Pressable
        accessibilityRole="button"
        accessibilityLabel={gt`Close help`}
        accessibilityElementsHidden
        importantForAccessibility="no-hide-descendants"
        onPress={props.onClose}
        style={{ position: "absolute", left: 0, right: 0, top: 0, bottom: 0 }}
      />
      <View
        testID="mirror-help"
        style={{ position: "absolute", left, top, width, maxHeight: height }}
        className="gap-[4px] rounded-[16px] border border-white/[0.08] bg-[#1C1D20] p-[12px]"
      >
        <AppText accessibilityRole="header" className={`text-[14px] font-t3-bold ${CHROME_TEXT}`}>
          {props.mode === "touchpad" ? gt`Trackpad gestures` : gt`Direct Touch gestures`}
        </AppText>
        {rows.map((row) => (
          <AppText key={row} className={`text-[14px] ${CHROME_MUTED_TEXT}`}>
            {row}
          </AppText>
        ))}
      </View>
    </>
  );
}

/** The short face of each key; the accessible name stays the full word. */
const KEY_GLYPHS: Record<MirrorKeyName, string> = {
  escape: "esc",
  tab: "tab",
  left: "←",
  down: "↓",
  up: "↑",
  right: "→",
  return: "⏎",
};

/**
 * The single-row key accessory strip: special keys scroll sideways (never a
 * second row, never an orphan return) and the hide button stays pinned right.
 *
 * The 36-high face is never the whole touch target: the pressable keeps the
 * 44 pt / 48 dp minimums with vertical padding, and the face nests inside it.
 */
export function MirrorKeyStrip(props: {
  readonly rect: MirrorRect;
  readonly disabled: boolean;
  readonly onPress: (usage: number) => void;
  readonly onHide: () => void;
  readonly hideLabel: string;
  readonly hideIcon: AppSymbolName;
}) {
  const gt = useGT();
  const ios = Platform.OS === "ios";
  const labels: Record<MirrorKeyName, string> = {
    escape: gt`Escape key`,
    tab: gt`Tab key`,
    left: gt`Arrow left key`,
    down: gt`Arrow down key`,
    up: gt`Arrow up key`,
    right: gt`Arrow right key`,
    return: gt`Return key`,
  };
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
      className={`flex-row items-center gap-[4px] border-t px-[8px] ${
        ios ? "border-white/[0.12] bg-[rgba(24,24,26,0.94)]" : "border-white/[0.08] bg-[#141517]"
      }`}
    >
      <ScrollView
        horizontal
        bounces={false}
        showsHorizontalScrollIndicator={false}
        keyboardShouldPersistTaps="always"
        className="flex-1"
        contentContainerStyle={{ alignItems: "center", gap: 6 }}
      >
        {MIRROR_KEY_ROW.map((entry) => (
          <Pressable
            key={entry.name}
            accessibilityRole="button"
            accessibilityLabel={labels[entry.name]}
            accessibilityState={{ disabled: props.disabled }}
            disabled={props.disabled}
            onPress={() => props.onPress(entry.usage)}
            className={[
              "shrink-0 items-center justify-center py-[4px] android:py-[6px]",
              TOUCH_MIN,
              props.disabled ? DISABLED_WASH : "active:opacity-70",
            ].join(" ")}
          >
            <View
              className={[
                "h-[36px] min-w-[44px] items-center justify-center px-[12px] android:min-w-[48px]",
                ios ? "rounded-[8px] bg-white/[0.14]" : "rounded-[12px] bg-[#26272B]",
              ].join(" ")}
            >
              <AppText
                numberOfLines={1}
                className={`text-[14px] font-t3-medium ${ios ? "text-[#FFFFFF]" : CHROME_TEXT}`}
              >
                {KEY_GLYPHS[entry.name]}
              </AppText>
            </View>
          </Pressable>
        ))}
      </ScrollView>
      <RoundButton label={props.hideLabel} icon={props.hideIcon} onPress={props.onHide} />
    </View>
  );
}
