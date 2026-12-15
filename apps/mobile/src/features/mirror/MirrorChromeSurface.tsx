/**
 * The Mirror chrome surfaces from the Neon rail spec §4: top bar, corner
 * buttons, the Duo's 56 pt right rail and the help sheet. `deriveMirrorChrome`
 * decides placement; these components only draw the rects and report presses.
 */

import { useGT } from "gt-react-native";
import { useState, type ElementRef, type ReactNode, type Ref } from "react";
import { Platform, Pressable, ScrollView, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import type { MirrorInputMode } from "../../../modules/appshare-mirror/src/index.ts";
import type { MirrorRect } from "./mirrorLayout.ts";
import {
  MIRROR_KEY_ROW,
  MIRROR_MODIFIERS,
  MIRROR_SHORTCUT_KEYS,
  mirrorModifierMask,
  type MirrorKeyName,
  type MirrorModifierName,
} from "./mirrorKeys.ts";

const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

/** Neon spec §3.1: fixed round target — 48 dp on Android, 44 pt on iOS. */
const ROUND_SIZE = "size-11 android:size-12";

/** Neon spec §6.1: chrome icon optical size — 22 dp Android, 18 pt iOS. */
const ROUND_ICON_SIZE = Platform.OS === "android" ? 22 : 18;

/** Neon spec §5.2: overflow row leading icon — 20 dp Android, 16 pt iOS. */
const MENU_ICON_SIZE = Platform.OS === "android" ? 20 : 16;

/** Neon spec §6.1: secondary-destructive X icon — rose tint, never solid red. */
const DESTRUCTIVE_ICON_TINT = Platform.OS === "ios" ? "accent-[#FF6961]" : "accent-[#FF8A8D]";

/** Neon spec §6.2: active toggle fill — M3 primary Android, iOS blue. */
const ACTIVE_FILL = Platform.OS === "ios" ? "bg-[#0A84FF]" : "bg-primary";
/** Text on the active fill: white on iOS blue, on-primary on Android. */
const ACTIVE_TEXT = Platform.OS === "ios" ? "text-white" : "text-primary-foreground";

/** Neon spec §6.2: disabled icon past the 0.38 wash. */
const DISABLED_ICON_TINT = Platform.OS === "ios" ? "accent-[#8E8E93]" : "accent-[#818181]";

/** Neon spec §3.1: bar edge inset — 12 dp Android, 16 pt iPad. */
const BAR_INSET = Platform.OS === "ios" ? "px-4" : "px-3";

/**
 * Neon spec §6.1: the tonal circle both grammars rest on
 * (`#222326` surfaceContainerHigh, no heavy border).
 */
const ROUND_BUTTON = `${HIT_TARGET} ${ROUND_SIZE} items-center justify-center rounded-full bg-[#222326]`;

export type MirrorChromeActions = {
  readonly displayButtonRef?: Ref<ElementRef<typeof Pressable>>;
  readonly displayName: string;
  readonly displayDisabled: boolean;
  readonly onOpenDisplay: () => void;
  readonly onDisconnect: () => void;
  readonly onHelp: () => void;
  readonly onOverflow: () => void;
  readonly helpVisible: boolean;
};

export type MirrorKeyboardControl = {
  readonly checked: boolean;
  readonly disabled: boolean;
  readonly onToggle: () => void;
};

/** Direct Touch or Trackpad, one press away instead of two levels into ⋯. */
export type MirrorInputModeToggle = {
  readonly mode: MirrorInputMode;
  readonly disabled: boolean;
  readonly onSelect: (mode: MirrorInputMode) => void;
};

function InputModeButton(props: { readonly control: MirrorInputModeToggle }) {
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
    />
  );
}

function RoundButton(props: {
  readonly buttonRef?: Ref<ElementRef<typeof Pressable>>;
  readonly label: string;
  readonly icon: AppSymbolName;
  readonly onPress: () => void;
  readonly disabled?: boolean;
  readonly active?: boolean;
  readonly destructive?: boolean;
}) {
  return (
    <Pressable
      ref={props.buttonRef}
      accessibilityRole="button"
      accessibilityLabel={props.label}
      accessibilityState={{ disabled: props.disabled === true, selected: props.active === true }}
      disabled={props.disabled}
      onPress={props.onPress}
      className={[
        ROUND_BUTTON,
        // M3 Expressive selected shape: the circle morphs to a squircle.
        props.active ? `rounded-2xl ${ACTIVE_FILL}` : "",
        // Secondary-destructive tonal rose; a press deepens it, never to red.
        props.destructive ? "bg-[#2B1517] active:bg-[#421B1F]" : "",
        // Disabled washes to 0.38 with no press feedback at all.
        props.disabled
          ? "opacity-[0.38]"
          : "active:rounded-2xl active:opacity-70 active:scale-[0.95]",
      ].join(" ")}
    >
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
                : "accent-secondary-foreground"
        }
      />
    </Pressable>
  );
}

/** One row on Galaxy/iPad: X, Display title + picker, spacer, input mode, ?, overflow. */
export function MirrorTopBar(
  props: MirrorChromeActions & {
    readonly rect: MirrorRect;
    readonly keyboard: MirrorKeyboardControl | null;
    readonly inputMode?: MirrorInputModeToggle | null;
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
      className={`flex-row items-center gap-1 ${BAR_INSET}`}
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
        accessibilityState={{ disabled: props.displayDisabled }}
        disabled={props.displayDisabled}
        onPress={props.onOpenDisplay}
        className={[
          "h-11 shrink flex-row items-center gap-1.5 rounded-full px-2 android:h-12",
          props.displayDisabled ? "opacity-[0.38]" : "active:bg-[#1F2024]",
        ].join(" ")}
      >
        <View className="size-7 items-center justify-center rounded-full bg-[#282A2E]">
          <SymbolView
            name="desktopcomputer"
            size={16}
            tintColorClassName="accent-secondary-foreground"
          />
        </View>
        <AppText
          numberOfLines={1}
          ellipsizeMode="middle"
          className="max-w-[240px] shrink text-[15px] font-t3-medium text-foreground"
        >
          {props.displayName}
        </AppText>
        <SymbolView name="chevron.down" size={12} tintColorClassName="accent-foreground-muted" />
      </Pressable>
      <View className="flex-1" />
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
          label={gt`Gestures and help`}
          icon={"questionmark.bubble"}
          onPress={props.onHelp}
        />
      ) : null}
      <RoundButton label={gt`More options`} icon={"ellipsis"} onPress={props.onOverflow} />
    </View>
  );
}

/** The Duo's right rail, top to bottom per spec §4.4. */
export function MirrorDuoRail(
  props: MirrorChromeActions & {
    readonly rect: MirrorRect;
    readonly keyboard: MirrorKeyboardControl | null;
    readonly inputMode?: MirrorInputModeToggle | null;
  },
) {
  const gt = useGT();
  const divider = (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      className="h-px w-6 self-center bg-border"
    />
  );
  return (
    <GlassSurface
      testID="mirror-chrome"
      glassEffectStyle="regular"
      style={{
        position: "absolute",
        left: props.rect.x,
        top: props.rect.y,
        width: props.rect.width,
        maxHeight: props.rect.height,
        borderRadius: 28,
      }}
      className="items-center gap-1 px-1.5 py-1.5"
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
      />
      {props.inputMode ? <InputModeButton control={props.inputMode} /> : null}
      <RoundButton label={gt`More options`} icon={"ellipsis"} onPress={props.onOverflow} />
      {props.helpVisible ? (
        <RoundButton
          label={gt`Gestures and help`}
          icon={"questionmark.bubble"}
          onPress={props.onHelp}
        />
      ) : null}
      {props.keyboard !== null ? (
        <>
          {divider}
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
        </>
      ) : null}
    </GlassSurface>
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
      className="overflow-hidden rounded-[20px] border border-white/[0.08] bg-[#1C1D20] py-1"
    >
      {props.onBack ? (
        <Pressable
          accessibilityRole="button"
          accessibilityLabel={gt`Back`}
          onPress={props.onBack}
          className="min-h-[48px] flex-row items-center gap-2 px-4 active:bg-white/10"
        >
          <SymbolView name="chevron.left" size={16} tintColorClassName="accent-foreground" />
          <AppText className="text-sm font-t3-bold text-foreground">{props.title}</AppText>
        </Pressable>
      ) : null}
      {props.children}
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
  readonly destructive?: boolean;
  readonly onPress: () => void;
}) {
  return (
    <Pressable
      accessibilityRole="menuitem"
      accessibilityLabel={props.title}
      accessibilityValue={props.value ? { text: props.value } : undefined}
      accessibilityState={{ disabled: props.disabled === true, checked: props.checked }}
      disabled={props.disabled}
      onPress={props.onPress}
      className={[
        "min-h-[48px] flex-row items-center gap-3 px-4",
        // The selected radio/toggle row carries its subtle tonal fill.
        props.checked === true ? "bg-[#232B3D] rounded-xl" : "",
        props.disabled ? "opacity-[0.38]" : "active:bg-white/10",
      ].join(" ")}
    >
      <SymbolView
        name={props.icon}
        size={MENU_ICON_SIZE}
        tintColorClassName={props.destructive ? "accent-danger" : "accent-foreground-muted"}
      />
      <AppText className="shrink flex-1 text-[15px] font-t3-medium text-foreground">
        {props.title}
      </AppText>
      {props.value ? (
        <AppText numberOfLines={1} className="max-w-[40%] text-sm text-foreground-muted">
          {props.value}
        </AppText>
      ) : null}
      {props.checked === true ? (
        <SymbolView name="checkmark" size={16} tintColorClassName="accent-primary-text" />
      ) : null}
      {props.chevron === true ? (
        <SymbolView name="chevron.right" size={14} tintColorClassName="accent-foreground-muted" />
      ) : null}
    </Pressable>
  );
}

export type MirrorMenuChoice<T extends string | number> = {
  readonly value: T;
  readonly label: string;
};

/**
 * A root menu row that sets its value in place: the title over a pill of
 * 2 to 4 choices, so Input or Frame rate is one tap with no submenu. The
 * same pill on Galaxy and iPhone; only the selected fill follows the platform.
 */
export function MirrorMenuChoiceRow<T extends string | number>(props: {
  readonly icon: AppSymbolName;
  readonly title: string;
  readonly choices: readonly MirrorMenuChoice<T>[];
  readonly selected: T;
  readonly disabled?: boolean;
  readonly note?: string | null;
  readonly onSelect: (value: T) => void;
}) {
  return (
    <View
      accessibilityRole="radiogroup"
      accessibilityLabel={props.title}
      className={["gap-2 px-4 py-2", props.disabled ? "opacity-[0.38]" : ""].join(" ")}
    >
      <View className="flex-row items-center gap-3">
        <SymbolView
          name={props.icon}
          size={MENU_ICON_SIZE}
          tintColorClassName="accent-foreground-muted"
        />
        <AppText className="shrink flex-1 text-[15px] font-t3-medium text-foreground">
          {props.title}
        </AppText>
      </View>
      <View className="flex-row gap-1 rounded-full bg-white/[0.06] p-1">
        {props.choices.map((choice) => {
          const on = choice.value === props.selected;
          return (
            <Pressable
              key={String(choice.value)}
              accessibilityRole="radio"
              accessibilityLabel={choice.label}
              accessibilityState={{ disabled: props.disabled === true, checked: on }}
              disabled={props.disabled}
              onPress={() => {
                if (!on) props.onSelect(choice.value);
              }}
              className={[
                "min-h-[44px] flex-1 items-center justify-center rounded-full px-2 android:min-h-[48px]",
                on ? ACTIVE_FILL : props.disabled ? "" : "active:bg-white/10",
              ].join(" ")}
            >
              <AppText
                numberOfLines={1}
                className={[
                  "text-[13px] font-t3-medium",
                  on ? ACTIVE_TEXT : "text-secondary-foreground",
                ].join(" ")}
              >
                {choice.label}
              </AppText>
            </Pressable>
          );
        })}
      </View>
      {props.note ? (
        <AppText className="text-xs text-foreground-muted">{props.note}</AppText>
      ) : null}
    </View>
  );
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
  const top = Math.max(
    props.safeArea.top + 8,
    Math.min(below, props.window.height - props.safeArea.bottom - 8 - height),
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
        style={{ position: "absolute", left, top, width, maxHeight: height }}
        className="gap-1 rounded-2xl border border-white/[0.08] bg-[#1C1D20] p-3"
      >
        <AppText accessibilityRole="header" className="text-sm font-t3-bold text-foreground">
          {props.mode === "touchpad" ? gt`Trackpad gestures` : gt`Direct Touch gestures`}
        </AppText>
        {rows.map((row) => (
          <AppText key={row} className="text-sm text-foreground-muted">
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

const MODIFIER_GLYPHS: Record<MirrorModifierName, string> = {
  control: "⌃",
  option: "⌥",
  shift: "⇧",
  command: "⌘",
};

/** Neon spec §4.3: 36-high keys with a 48 min-width inside the strip. */
const STRIP_KEY =
  "h-9 min-h-[36px] min-w-[44px] shrink-0 items-center justify-center rounded-xl px-3 android:min-w-[48px]";

/**
 * The single-row key strip: keys scroll sideways, hide stays pinned right.
 * ⌃ ⌥ ⇧ ⌘ are sticky toggles that ride the next key (⌘Tab, ⌥←); while one is
 * latched the row adds shortcut letters and space (⌘C, ⌘Space), then lets go.
 */
export function MirrorKeyStrip(props: {
  readonly rect: MirrorRect;
  readonly disabled: boolean;
  /** The exact HID usage and the latched modifier bits (0 when none). */
  readonly onPress: (usage: number, modifiers: number) => void;
  readonly onHide: () => void;
  readonly hideLabel: string;
  readonly hideIcon: AppSymbolName;
}) {
  const gt = useGT();
  const [latched, setLatched] = useState<ReadonlySet<MirrorModifierName>>(() => new Set());
  const labels: Record<MirrorKeyName, string> = {
    escape: gt`Escape key`,
    tab: gt`Tab key`,
    left: gt`Arrow left key`,
    down: gt`Arrow down key`,
    up: gt`Arrow up key`,
    right: gt`Arrow right key`,
    return: gt`Return key`,
  };
  const modifierLabels: Record<MirrorModifierName, string> = {
    control: gt({ context: "Mac modifier key" })`Control`,
    option: gt({ context: "Mac modifier key" })`Option`,
    shift: gt({ context: "Mac modifier key" })`Shift`,
    command: gt({ context: "Mac modifier key" })`Command`,
  };
  const toggle = (name: MirrorModifierName) => {
    setLatched((current) => {
      const next = new Set(current);
      if (next.has(name)) next.delete(name);
      else next.add(name);
      return next;
    });
  };
  const send = (usage: number) => {
    props.onPress(usage, mirrorModifierMask(latched));
    if (latched.size > 0) setLatched(new Set());
  };
  const keyClass = (active: boolean) =>
    [
      STRIP_KEY,
      active ? ACTIVE_FILL : "bg-[#26272B]",
      props.disabled ? "opacity-60" : "active:opacity-70",
    ].join(" ");
  const keyText = (active: boolean) =>
    active ? `text-sm font-t3-medium ${ACTIVE_TEXT}` : "text-sm font-t3-medium text-foreground";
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
      <ScrollView
        horizontal
        bounces={false}
        showsHorizontalScrollIndicator={false}
        keyboardShouldPersistTaps="always"
        className="flex-1"
        contentContainerStyle={{ alignItems: "center", gap: 6 }}
      >
        {MIRROR_MODIFIERS.map((entry) => {
          const on = latched.has(entry.name);
          return (
            <Pressable
              key={entry.name}
              accessibilityRole="button"
              accessibilityLabel={modifierLabels[entry.name]}
              accessibilityState={{ disabled: props.disabled, selected: on }}
              disabled={props.disabled}
              onPress={() => toggle(entry.name)}
              className={keyClass(on)}
            >
              <AppText numberOfLines={1} className={keyText(on)}>
                {MODIFIER_GLYPHS[entry.name]}
              </AppText>
            </Pressable>
          );
        })}
        <View className="mx-1 h-5 w-px shrink-0 bg-white/[0.12]" />
        {MIRROR_KEY_ROW.map((entry) => (
          <Pressable
            key={entry.name}
            accessibilityRole="button"
            accessibilityLabel={labels[entry.name]}
            accessibilityState={{ disabled: props.disabled }}
            disabled={props.disabled}
            onPress={() => send(entry.usage)}
            className={keyClass(false)}
          >
            <AppText numberOfLines={1} className={keyText(false)}>
              {KEY_GLYPHS[entry.name]}
            </AppText>
          </Pressable>
        ))}
        {latched.size > 0
          ? MIRROR_SHORTCUT_KEYS.map((entry) => (
              <Pressable
                key={`shortcut-${entry.usage}`}
                accessibilityRole="button"
                accessibilityLabel={entry.usage === 44 ? gt`Space key` : entry.label}
                accessibilityState={{ disabled: props.disabled }}
                disabled={props.disabled}
                onPress={() => send(entry.usage)}
                className={keyClass(false)}
              >
                <AppText numberOfLines={1} className={keyText(false)}>
                  {entry.usage === 44 ? gt({ context: "space bar key face" })`space` : entry.label}
                </AppText>
              </Pressable>
            ))
          : null}
      </ScrollView>
      <View className="shrink-0">
        <RoundButton label={props.hideLabel} icon={props.hideIcon} onPress={props.onHide} />
      </View>
    </View>
  );
}
