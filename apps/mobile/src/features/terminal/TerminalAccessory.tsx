import { useGT } from "gt-react-native";
import { useEffect, useMemo, useRef } from "react";
import { Platform, View } from "react-native";
import { KeyboardStickyView } from "react-native-keyboard-controller";

import {
  ComposerToolbarButton,
  ComposerToolbarRow,
  ComposerToolbarScroller,
} from "../../components/ComposerToolbar";
import type { AppBarMenuItem } from "../../components/ui/AppBar.types";
import { useFormattingLocale } from "../../i18n/formattingLocale";
import {
  MAX_TERMINAL_FONT_SIZE,
  MIN_TERMINAL_FONT_SIZE,
  TERMINAL_FONT_SIZE_STEP,
} from "../../lib/appearancePreferences";
import { useKeyHoldRepeat } from "../../lib/keyHoldRepeat";
import { useScreenReaderEnabled } from "../../lib/useScreenReaderEnabled";
import type { HostPlatform, PendingModifier } from "./terminalInput";
import {
  stripKeySequence,
  type TerminalCursorKeysMode,
  type TerminalStripKey,
} from "./terminalKeySequences";
import type { TerminalTheme } from "./terminalTheme";

const TERMINAL_ACCESSORY_VERTICAL_PADDING = 4;
const TERMINAL_ACCESSORY_BORDER_WIDTH = 1;
export const TERMINAL_ACCESSORY_HEIGHT =
  (Platform.OS === "android" ? 48 : 44) +
  TERMINAL_ACCESSORY_VERTICAL_PADDING * 2 +
  TERMINAL_ACCESSORY_BORDER_WIDTH;

/** Arrows repeat while held; every other key stays one press. */
const REPEATABLE_KEYS: ReadonlySet<string> = new Set(["up", "down", "left", "right"]);

export type TerminalToolbarAction =
  | {
      readonly kind: "send";
      readonly key:
        | "up"
        | "down"
        | "left"
        | "right"
        | "esc"
        | "tab"
        | "tilde"
        | "pipe"
        | "slash"
        | "dash";
      readonly label: string;
      readonly data: string;
      /** A hold's repeat: the modifier the hold started with, kept for every repeat. */
      readonly holdModifier?: PendingModifier | null;
    }
  | { readonly kind: "clear"; readonly key: "clear"; readonly label: string }
  | {
      readonly kind: "modifier";
      readonly key: "cmd" | "ctrl" | "alt";
      readonly label: string;
      readonly modifier: PendingModifier;
    };

/** A hold's repeat action: the send keeps the modifier captured at its start. */
function heldRepeat(
  action: TerminalToolbarAction,
  modifier: PendingModifier | null,
): TerminalToolbarAction {
  return action.kind === "send" ? { ...action, holdModifier: modifier } : action;
}

export function useTerminalFontMenu(props: {
  readonly fontSize: number;
  readonly onDecreaseFontSize: () => void;
  readonly onIncreaseFontSize: () => void;
}): AppBarMenuItem {
  const gt = useGT();
  const locale = useFormattingLocale();
  const fontSizeFormat = new Intl.NumberFormat(locale, {
    minimumFractionDigits: 1,
    maximumFractionDigits: 1,
  });
  return {
    id: "text-size",
    title: gt`Text size`,
    icon: "textformat.size",
    inline: true,
    items: [
      {
        id: "font-decrease",
        title: gt`A- ${{
          size: fontSizeFormat.format(
            Math.max(MIN_TERMINAL_FONT_SIZE, props.fontSize - TERMINAL_FONT_SIZE_STEP),
          ),
        }} pt`,
        disabled: props.fontSize <= MIN_TERMINAL_FONT_SIZE,
        onPress: props.onDecreaseFontSize,
      },
      {
        id: "font-increase",
        title: gt`A+ ${{
          size: fontSizeFormat.format(
            Math.min(MAX_TERMINAL_FONT_SIZE, props.fontSize + TERMINAL_FONT_SIZE_STEP),
          ),
        }} pt`,
        disabled: props.fontSize >= MAX_TERMINAL_FONT_SIZE,
        onPress: props.onIncreaseFontSize,
      },
    ],
  };
}

export function TerminalAccessory({
  hostPlatform,
  terminalTheme,
  pendingModifier,
  cursorKeys = "normal",
  onPress,
  onPaste,
  onDismiss,
  keyLabel,
  insets,
}: {
  readonly hostPlatform: HostPlatform;
  readonly terminalTheme: TerminalTheme;
  readonly pendingModifier: PendingModifier | null;
  /** DECCKM of the shown terminal; arrows flip to SS3 in application mode. */
  readonly cursorKeys?: TerminalCursorKeysMode;
  readonly onPress: (action: TerminalToolbarAction) => void;
  readonly onPaste?: () => void;
  /** Absent on the iPhone Duo, where the edge rail's Keyboard closes it. */
  readonly onDismiss?: (() => void) | undefined;
  readonly insets?: { left: number; right: number; bottom: number };
  readonly keyLabel?: (key: TerminalToolbarAction["key"]) => string | undefined;
}) {
  const gt = useGT();
  // Glyph-only keys (arrows, punctuation) and abbreviated keys (esc, tab) may
  // be skipped or misread by a screen reader; name them instead. A route can
  // still override any name through keyLabel.
  const defaultKeyLabel = (key: TerminalToolbarAction["key"]): string | undefined => {
    switch (key) {
      case "up":
        return gt`Arrow up key`;
      case "down":
        return gt`Arrow down key`;
      case "left":
        return gt`Arrow left key`;
      case "right":
        return gt`Arrow right key`;
      case "esc":
        return gt`Escape key`;
      case "tab":
        return gt`Tab key`;
      case "tilde":
        return gt`Tilde key`;
      case "pipe":
        return gt`Pipe key`;
      case "slash":
        return gt`Slash key`;
      case "dash":
        return gt`Dash key`;
      case "cmd":
        return gt`Command key`;
      case "ctrl":
        return gt`Control key`;
      case "alt":
        // A Mac calls this key Option; every other host shows ALT.
        return hostPlatform === "mac" ? gt`Option key` : gt`Alt key`;
      case "clear":
        return gt`Clear`;
      default:
        return undefined;
    }
  };
  const screenReader = useScreenReaderEnabled();
  const hold = useKeyHoldRepeat({ enabled: screenReader !== true });
  const onPressRef = useRef(onPress);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a running hold must call the latest send path, not the one from its first render
  useEffect(() => {
    onPressRef.current = onPress;
  }, [onPress]);
  const terminalToolbarActions = useMemo<ReadonlyArray<TerminalToolbarAction>>(() => {
    const modifierActions: ReadonlyArray<TerminalToolbarAction> =
      hostPlatform === "mac"
        ? [
            { kind: "modifier", key: "cmd", label: "cmd", modifier: "meta" },
            { kind: "modifier", key: "ctrl", label: "ctrl", modifier: "ctrl" },
          ]
        : [
            { kind: "modifier", key: "ctrl", label: "ctrl", modifier: "ctrl" },
            { kind: "modifier", key: "alt", label: "alt", modifier: "meta" },
          ];

    const send = (key: TerminalStripKey, label: string): TerminalToolbarAction => ({
      kind: "send",
      key,
      label,
      data: stripKeySequence(key, cursorKeys),
    });

    return [
      send("up", "↑"),
      send("down", "↓"),
      send("left", "←"),
      send("right", "→"),
      send("esc", "esc"),
      ...modifierActions,
      send("tab", "tab"),
      { kind: "clear", key: "clear", label: "clear" },
      send("tilde", "~"),
      send("pipe", "|"),
      send("slash", "/"),
      send("dash", "-"),
    ];
  }, [cursorKeys, hostPlatform]);
  return (
    <KeyboardStickyView
      style={{
        position: "absolute",
        bottom: insets?.bottom ?? 0,
        left: insets?.left ?? 0,
        right: insets?.right ?? 0,
      }}
      offset={{ closed: 0, opened: 0 }}
    >
      <View
        className="border-t"
        style={{
          backgroundColor: terminalTheme.background,
          borderTopColor: terminalTheme.border,
          minHeight: TERMINAL_ACCESSORY_HEIGHT,
        }}
      >
        <ComposerToolbarRow
          paddingBottom={TERMINAL_ACCESSORY_VERTICAL_PADDING}
          paddingHorizontal={8}
          paddingTop={TERMINAL_ACCESSORY_VERTICAL_PADDING}
        >
          <ComposerToolbarScroller
            contentPaddingRight={2}
            fadeOpaque={terminalTheme.background}
            fadeTransparent={`${terminalTheme.background}00`}
            onScrollBeginDrag={hold.stop}
          >
            {terminalToolbarActions.map((action) => {
              const active = action.kind === "modifier" && pendingModifier === action.modifier;
              const repeatable = action.kind === "send" && REPEATABLE_KEYS.has(action.key);

              return (
                <ComposerToolbarButton
                  key={action.key}
                  accessibilityLabel={keyLabel?.(action.key) ?? defaultKeyLabel(action.key)}
                  active={active}
                  label={action.label}
                  maxWidth={120}
                  minWidth={action.label.length > 1 ? 56 : 44}
                  onPress={() => {
                    // A hold that already repeated owns its release: not also a tap.
                    if (repeatable && hold.consumeRepeated()) return;
                    onPress(action);
                  }}
                  onPressIn={
                    // A hold pins the latch it started with: every repeat carries
                    // it, while the route's one-shot latch is spent once.
                    repeatable
                      ? () => {
                          const held = heldRepeat(action, pendingModifier);
                          hold.start(() => onPressRef.current(held));
                        }
                      : undefined
                  }
                  onPressOut={repeatable ? hold.stop : undefined}
                  showChevron={false}
                  textTransform={
                    action.kind === "modifier" || action.kind === "clear" ? "uppercase" : "none"
                  }
                />
              );
            })}
          </ComposerToolbarScroller>
          {onPaste ? (
            <ComposerToolbarButton
              accessibilityLabel={gt({ context: "verb" })`Paste`}
              icon={{ ios: "doc.on.clipboard", android: "content_paste" }}
              onPress={onPaste}
              showChevron={false}
            />
          ) : null}
          {onDismiss ? (
            <ComposerToolbarButton
              accessibilityLabel={gt`Dismiss keyboard`}
              icon={{ ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }}
              onPress={onDismiss}
              showChevron={false}
            />
          ) : null}
        </ComposerToolbarRow>
      </View>
    </KeyboardStickyView>
  );
}
