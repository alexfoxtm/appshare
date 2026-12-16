/**
 * The Mirror command strip: sticky modifiers, the compact key row, the
 * function row and clipboard paste on one horizontally scrolling line. While a
 * modifier is latched, the shortcut letters (C, V, X, Z ... and space) appear
 * right after the modifiers, where the thumb already is. Each
 * press is refused while disabled - no key without a live control grant -
 * and paste is drawn disabled when no text sender exists.
 */

import * as Clipboard from "expo-clipboard";
import { useGT } from "gt-react-native";
import { useRef, useState } from "react";
import { Pressable, ScrollView, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import {
  MIRROR_FUNCTION_KEYS,
  MIRROR_MODIFIER_KEYS,
  MIRROR_NO_MODIFIERS,
  MIRROR_SHORTCUT_KEYS,
  takeMirrorModifiers,
  toggleMirrorModifier,
  type MirrorModifierBits,
  type MirrorModifierName,
} from "./mirrorCommandKeys.ts";
import { MIRROR_KEY_ROW, type MirrorKeyName } from "./mirrorKeys.ts";

/** The same target rule as the capsule's chips: 44 pt iOS, 48 dp Android. */
const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

/** The short face of each key; the accessible name stays the full word. */
const KEY_GLYPHS: Record<MirrorKeyName, string> = {
  escape: "esc",
  tab: "tab",
  left: "←",
  down: "↓",
  up: "↑",
  right: "→",
  return: "⏎",
  forwardDelete: "del",
  home: "home",
  end: "end",
  pageUp: "pg↑",
  pageDown: "pg↓",
};

const MODIFIER_GLYPHS: Record<MirrorModifierName, string> = {
  command: "⌘",
  option: "⌥",
  shift: "⇧",
  control: "⌃",
};

function KeyButton(props: {
  readonly label: string;
  readonly glyph: string;
  /** One extra spoken value, e.g. the function key's own face. */
  readonly value?: string;
  readonly hint?: string;
  readonly disabled: boolean;
  /** A sticky modifier currently armed for the next key. */
  readonly selected?: boolean;
  readonly onPress: () => void;
}) {
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={props.label}
      accessibilityValue={props.value === undefined ? undefined : { text: props.value }}
      accessibilityHint={props.hint}
      accessibilityState={{
        disabled: props.disabled,
        // Only a sticky modifier has a selection; ordinary keys stay silent.
        ...(props.selected === undefined ? {} : { selected: props.selected }),
      }}
      disabled={props.disabled}
      onPress={props.onPress}
      className={[
        "shrink-0 items-center justify-center rounded-full px-3",
        HIT_TARGET,
        props.selected === true ? "bg-primary" : "bg-secondary",
        props.disabled ? "opacity-60" : "active:opacity-70",
      ].join(" ")}
    >
      <AppText
        numberOfLines={1}
        className={[
          "text-sm font-t3-medium",
          props.selected === true ? "text-primary-foreground" : "text-secondary-foreground",
        ].join(" ")}
      >
        {props.glyph}
      </AppText>
    </Pressable>
  );
}

/** A quiet seam between the strip's groups; decoration only. */
function StripDivider() {
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      className="h-6 w-px shrink-0 bg-border"
    />
  );
}

export function MirrorCommandStrip(props: {
  /** No live control grant, or an action is in flight: every press refuses. */
  readonly disabled: boolean;
  /** One HID key with the sticky modifier bits the key event schema carries. */
  readonly onPress: (usage: number, modifiers: MirrorModifierBits) => void;
  /**
   * Sends committed clipboard text to the Mac and re-validates the live grant
   * at delivery. Absent when this build has no text path; paste is then drawn
   * disabled with an honest hint instead of reading the clipboard and
   * dropping it.
   */
  readonly onPasteText?: ((text: string) => void) | undefined;
}) {
  const gt = useGT();
  const [latched, setLatched] = useState<MirrorModifierBits>(MIRROR_NO_MODIFIERS);
  // The ref is the press-time truth: two presses in one tick must not both
  // read a stale latch.
  const latchedRef = useRef<MirrorModifierBits>(MIRROR_NO_MODIFIERS);
  const commitLatch = (next: MirrorModifierBits) => {
    latchedRef.current = next;
    setLatched(next);
  };

  const modifierLabels: Record<MirrorModifierName, string> = {
    command: gt`Command key`,
    option: gt`Option key`,
    shift: gt`Shift key`,
    control: gt`Control key`,
  };
  const keyLabels: Record<MirrorKeyName, string> = {
    escape: gt`Escape key`,
    tab: gt`Tab key`,
    left: gt`Arrow left key`,
    down: gt`Arrow down key`,
    up: gt`Arrow up key`,
    right: gt`Arrow right key`,
    return: gt`Return key`,
    forwardDelete: gt`Forward delete key`,
    home: gt`Home key`,
    end: gt`End key`,
    pageUp: gt`Page up key`,
    pageDown: gt`Page down key`,
  };
  const pasteAvailable = !props.disabled && props.onPasteText !== undefined;

  const pressModifier = (name: MirrorModifierName) => {
    if (props.disabled) return;
    commitLatch(toggleMirrorModifier(latchedRef.current, name));
  };

  const pressKey = (usage: number) => {
    if (props.disabled) return;
    // The event carries the latch and the latch clears: one modifier, one key.
    const { modifiers } = takeMirrorModifiers(latchedRef.current);
    if (latchedRef.current !== MIRROR_NO_MODIFIERS) commitLatch(MIRROR_NO_MODIFIERS);
    props.onPress(usage, modifiers);
  };

  const paste = () => {
    if (!pasteAvailable) return;
    void Clipboard.getStringAsync()
      .then((text) => {
        if (text.length === 0) return;
        props.onPasteText?.(text);
      })
      .catch(() => {
        // An unreadable clipboard pastes nothing; it never sends a stub.
      });
  };

  return (
    <View
      accessibilityRole="toolbar"
      accessibilityLabel={gt`Command keys`}
      className="flex-row items-center"
    >
      <ScrollView
        horizontal
        bounces={false}
        showsHorizontalScrollIndicator={false}
        keyboardShouldPersistTaps="always"
        contentContainerStyle={{ alignItems: "center", gap: 6 }}
      >
        {MIRROR_MODIFIER_KEYS.map((entry) => (
          <KeyButton
            key={entry.name}
            label={modifierLabels[entry.name]}
            glyph={MODIFIER_GLYPHS[entry.name]}
            hint={gt`Applies to the next key`}
            disabled={props.disabled}
            selected={(latched & entry.bit) !== 0}
            onPress={() => pressModifier(entry.name)}
          />
        ))}
        {latched !== MIRROR_NO_MODIFIERS ? (
          <>
            <StripDivider />
            {MIRROR_SHORTCUT_KEYS.map((entry) =>
              entry.name === "space" ? (
                <KeyButton
                  key={entry.name}
                  label={gt`Space key`}
                  glyph={gt`space`}
                  disabled={props.disabled}
                  onPress={() => pressKey(entry.usage)}
                />
              ) : (
                <KeyButton
                  key={entry.name}
                  label={gt`Letter key`}
                  glyph={entry.name.toUpperCase()}
                  value={entry.name.toUpperCase()}
                  disabled={props.disabled}
                  onPress={() => pressKey(entry.usage)}
                />
              ),
            )}
          </>
        ) : null}
        <StripDivider />
        {MIRROR_KEY_ROW.map((entry) => (
          <KeyButton
            key={entry.name}
            label={keyLabels[entry.name]}
            glyph={KEY_GLYPHS[entry.name]}
            disabled={props.disabled}
            onPress={() => pressKey(entry.usage)}
          />
        ))}
        <StripDivider />
        {MIRROR_FUNCTION_KEYS.map((entry, index) => (
          <KeyButton
            key={entry.name}
            label={gt`Function key`}
            glyph={`F${index + 1}`}
            value={`F${index + 1}`}
            disabled={props.disabled}
            onPress={() => pressKey(entry.usage)}
          />
        ))}
        <StripDivider />
        <KeyButton
          label={gt`Paste from clipboard`}
          glyph={gt`paste`}
          hint={
            pasteAvailable
              ? undefined
              : props.disabled
                ? undefined
                : gt`This build cannot send text to the Mac`
          }
          disabled={!pasteAvailable}
          onPress={paste}
        />
      </ScrollView>
    </View>
  );
}
