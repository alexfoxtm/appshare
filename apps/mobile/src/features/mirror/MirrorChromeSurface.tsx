/**
 * The Mirror chrome surfaces from the Neon rail spec §4: the slim top bar on
 * Galaxy/iPad, the bottom-corner round buttons, the Duo's 56 pt right rail and
 * the anchored help sheet. One grammar per device class, resolved by
 * `deriveMirrorChrome`; these components only draw the rects and report
 * presses, never decide placement.
 */

import { useGT } from "gt-react-native";
import type { ElementRef, ReactNode, Ref } from "react";
import { Platform, Pressable, ScrollView, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import type { MirrorRect } from "./mirrorLayout.ts";
import { MIRROR_KEY_ROW, type MirrorKeyName } from "./mirrorKeys.ts";

const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

/** Spec §3.1: the round chrome control is 48 dp on Android, 44 pt on iOS. */
function roundControl(): { readonly size: number; readonly icon: number } {
  return Platform.OS === "android" ? { size: 48, icon: 22 } : { size: 44, icon: 18 };
}

/** Spec §3.2: one reserved rect, drawn absolutely and never centered. */
function chromeRectStyle(rect: MirrorRect) {
  return {
    position: "absolute" as const,
    left: rect.x,
    top: rect.y,
    width: rect.width,
    height: rect.height,
  };
}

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

function RoundButton(props: {
  readonly buttonRef?: Ref<ElementRef<typeof Pressable>>;
  readonly label: string;
  readonly icon: AppSymbolName;
  readonly onPress: () => void;
  readonly disabled?: boolean;
  readonly active?: boolean;
  readonly destructive?: boolean;
}) {
  const { size, icon } = roundControl();
  const shape = props.active === true && props.disabled !== true ? "rounded-2xl" : "rounded-full";
  const fill = props.disabled
    ? "bg-white/[0.06]"
    : props.active
      ? "bg-primary"
      : props.destructive
        ? "bg-[#2B1517]"
        : "bg-[#222326]";
  const press = props.disabled
    ? ""
    : props.destructive
      ? "active:scale-95 active:rounded-2xl active:bg-[#421B1F]"
      : "active:scale-95 active:rounded-2xl";
  return (
    <Pressable
      ref={props.buttonRef}
      accessibilityRole="button"
      accessibilityLabel={props.label}
      accessibilityState={{ disabled: props.disabled === true, selected: props.active === true }}
      disabled={props.disabled}
      onPress={props.onPress}
      style={{ width: size, height: size }}
      className={[
        "items-center justify-center",
        shape,
        fill,
        props.disabled ? "opacity-[0.38]" : press,
      ].join(" ")}
    >
      <SymbolView
        name={props.icon}
        size={icon}
        tintColorClassName={
          props.disabled
            ? "accent-icon-muted"
            : props.destructive
              ? "accent-danger-foreground"
              : props.active
                ? "accent-primary-foreground"
                : "accent-foreground"
        }
      />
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
      style={chromeRectStyle(props.rect)}
      className="flex-row items-center gap-1 px-3"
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
          <SymbolView name="desktopcomputer" size={16} tintColorClassName="accent-foreground" />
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
      <RoundButton label={gt`More options`} icon={"ellipsis"} onPress={props.onOverflow} />
      {props.helpVisible ? (
        <RoundButton
          label={gt`Gestures and help`}
          icon={"questionmark.bubble"}
          onPress={props.onHelp}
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
        <View style={chromeRectStyle(clipboardRect)}>
          <RoundButton
            label={gt`Send clipboard`}
            icon={{ ios: "doc.on.clipboard", android: "content_paste" }}
            onPress={onClipboard}
          />
        </View>
      ) : null}
      {keyboardRect !== null && keyboard !== null ? (
        <View style={chromeRectStyle(keyboardRect)}>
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
      className="overflow-hidden rounded-[20px] border border-white/10 bg-[#1C1D20] py-1"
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
        props.disabled ? "opacity-[0.38]" : "active:bg-white/10",
      ].join(" ")}
    >
      <SymbolView
        name={props.icon}
        size={20}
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
        <SymbolView name="checkmark" size={16} tintColorClassName="accent-primary" />
      ) : null}
      {props.chevron === true ? (
        <SymbolView name="chevron.right" size={14} tintColorClassName="accent-foreground-muted" />
      ) : null}
    </Pressable>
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
        className="gap-1 rounded-2xl border border-white/10 bg-[#1C1D20] p-3"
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

/**
 * The single-row key accessory strip: special keys scroll sideways (never a
 * second row, never an orphan return) and the hide button stays pinned right.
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
      className="flex-row items-center gap-1 border-t border-white/10 bg-[#141517] px-2"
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
              "shrink-0 items-center justify-center rounded-xl bg-[#26272B] px-3",
              HIT_TARGET,
              props.disabled ? "opacity-60" : "active:opacity-70",
            ].join(" ")}
          >
            <AppText numberOfLines={1} className="text-sm font-t3-medium text-foreground">
              {KEY_GLYPHS[entry.name]}
            </AppText>
          </Pressable>
        ))}
      </ScrollView>
      <RoundButton label={props.hideLabel} icon={props.hideIcon} onPress={props.onHide} />
    </View>
  );
}
