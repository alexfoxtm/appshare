/**
 * The Mirror command strip on one scrolling line. Held navigation keys repeat
 * as complete taps through the same send path, never a held-down Mac key, and
 * every exit cancels the hold; presses are refused while disabled.
 */

import * as Clipboard from "expo-clipboard";
import { useGT } from "gt-react-native";
import { useCallback, useEffect, useRef, useState } from "react";
import {
  Animated,
  AppState,
  Easing,
  Pressable,
  ScrollView,
  View,
  type LayoutChangeEvent,
  type NativeScrollEvent,
  type NativeSyntheticEvent,
} from "react-native";

import { AppText } from "../../components/ui/AppText";
import { startKeyHoldRepeat, type KeyHoldRepeat } from "../../lib/keyHoldRepeat";
import { useReduceMotion } from "./mirrorReduceMotion.ts";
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
import { MIRROR_KEY_ROW, type MirrorKey, type MirrorKeyName } from "./mirrorKeys.ts";

/** The same target rule as the capsule's chips: 44 pt iOS, 48 dp Android. */
const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

/** The strip's own surface: the edge fade paints over the row in it. */
const STRIP_SURFACE = "#141517";
/** The sideways fade that says the row continues past the edge. */
const EDGE_FADE_WIDTH = 18;
/**
 * The row's trailing inset. At the end of the scroll the last key would
 * otherwise end under the fade (the screenshot's cut-off "hor" of home);
 * the padding keeps it whole, just inside the fade.
 */
const EDGE_FADE_PAD = EDGE_FADE_WIDTH;
/** Scroll noise below this is not an edge. */
const EDGE_EPSILON = 4;
/**
 * The key's press shrink: 140 ms ease-out, inside the 120-160 ms band. A held
 * key repeats without a new press, so repeats never restart it, and reduced
 * motion keeps only the instant opacity tint.
 */
const KEY_PRESS_DURATION_MS = 140;
const KEY_PRESS_SCALE = 0.96;

/** A Pressable that accepts an Animated transform. */
const AnimatedPressable = Animated.createAnimatedComponent(Pressable);

/** One finger's hold on one repeatable key. */
type KeyHold = {
  readonly usage: number;
  /** The latch the hold carries: fixed for every repeat of this hold. */
  readonly modifiers: MirrorModifierBits;
  /** The repeat loop; wired right after the hold exists. */
  repeat: KeyHoldRepeat | null;
  /** At least one repeat went out: the release is not also a tap. */
  dispatched: boolean;
};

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
  /** A repeatable key's hold starts here; absent on every other key. */
  readonly onPressIn?: () => void;
  /** The finger lifted or left: the hold ends. */
  readonly onPressOut?: () => void;
  /** The platform asked for reduced motion: the press tints, never moves. */
  readonly reduceMotion: boolean;
}) {
  const [scale] = useState(() => new Animated.Value(1));
  // A strip that unmounts mid-press must not keep animating a dead value.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- stops the press animation with the unmounted key
  useEffect(() => () => scale.stopAnimation(), [scale]);
  const pressTo = (toValue: number) => {
    if (props.disabled || props.reduceMotion) return;
    scale.stopAnimation();
    Animated.timing(scale, {
      toValue,
      duration: KEY_PRESS_DURATION_MS,
      easing: Easing.out(Easing.quad),
      useNativeDriver: true,
    }).start();
  };
  return (
    <AnimatedPressable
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
      onPressIn={() => {
        pressTo(KEY_PRESS_SCALE);
        props.onPressIn?.();
      }}
      onPressOut={() => {
        pressTo(1);
        props.onPressOut?.();
      }}
      style={{ transform: [{ scale }] }}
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
    </AnimatedPressable>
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
  readonly onPress: (
    usage: number,
    modifiers: MirrorModifierBits,
    repeat?: AbortSignal,
  ) => Promise<string | null> | void;
  /**
   * Sends committed clipboard text to the Mac and re-validates the live grant
   * at delivery. Absent when this build or presentation has no text path;
   * Paste is then left out of the row instead of drawn as a dead key.
   */
  readonly onPasteText?: ((text: string) => void) | undefined;
  /** A screen reader keeps the strip one press at a time: no hold repeats. */
  readonly screenReader?: boolean;
  /** Room the floating rail takes on its side, kept clear while scrolling. */
  readonly contentInset?: { readonly left: number; readonly right: number };
}) {
  const gt = useGT();
  // One subscription for the row. An unknown preference counts as reduced
  // motion, the same rule `zoomAnimated` applies: never animate before the
  // platform has answered.
  const reduceMotion = useReduceMotion() !== false;
  // The row's viewport, content and offset decide which edge still hides keys:
  // a one-row strip has no room for a second row, so the fade is its cue.
  const scrollMetricsRef = useRef({
    contentWidth: 0,
    offsetX: 0,
    viewportWidth: 0,
    showLeftFade: false,
    showRightFade: false,
  });
  const [scrollEdges, setScrollEdges] = useState({ showLeftFade: false, showRightFade: false });
  const updateScrollEdges = useCallback(() => {
    const metrics = scrollMetricsRef.current;
    const maxOffset = Math.max(0, metrics.contentWidth - metrics.viewportWidth);
    const showLeftFade = metrics.offsetX > EDGE_EPSILON;
    const showRightFade = metrics.offsetX < maxOffset - EDGE_EPSILON;
    if (metrics.showLeftFade === showLeftFade && metrics.showRightFade === showRightFade) return;
    metrics.showLeftFade = showLeftFade;
    metrics.showRightFade = showRightFade;
    setScrollEdges({ showLeftFade, showRightFade });
  }, []);
  const onScrollLayout = useCallback(
    (event: LayoutChangeEvent) => {
      const { width } = event.nativeEvent.layout;
      if (scrollMetricsRef.current.viewportWidth === width) return;
      scrollMetricsRef.current.viewportWidth = width;
      updateScrollEdges();
    },
    [updateScrollEdges],
  );
  const onScrollContentSize = useCallback(
    (contentWidth: number) => {
      if (scrollMetricsRef.current.contentWidth === contentWidth) return;
      scrollMetricsRef.current.contentWidth = contentWidth;
      updateScrollEdges();
    },
    [updateScrollEdges],
  );
  const onScrollOffset = useCallback(
    (event: NativeSyntheticEvent<NativeScrollEvent>) => {
      const offsetX = event.nativeEvent.contentOffset.x;
      if (Math.abs(scrollMetricsRef.current.offsetX - offsetX) < 1) return;
      scrollMetricsRef.current.offsetX = offsetX;
      updateScrollEdges();
    },
    [updateScrollEdges],
  );
  const [latched, setLatched] = useState<MirrorModifierBits>(MIRROR_NO_MODIFIERS);
  // The ref is the press-time truth: two presses in one tick must not both
  // read a stale latch.
  const latchedRef = useRef<MirrorModifierBits>(MIRROR_NO_MODIFIERS);
  const commitLatch = useCallback((next: MirrorModifierBits) => {
    latchedRef.current = next;
    setLatched(next);
  }, []);

  const holdRef = useRef<KeyHold | null>(null);
  /** A hold that repeated owns its release; a new touch retires it. */
  const repeatDispatchedRef = useRef(false);
  const disabledRef = useRef(props.disabled);
  const onPressRef = useRef(props.onPress);

  const stopHold = useCallback(() => {
    const hold = holdRef.current;
    if (hold === null) return;
    holdRef.current = null;
    hold.repeat?.stop();
  }, []);

  /** The hold ends like one press: a latch it consumed clears once. */
  const endHold = useCallback(() => {
    const hold = holdRef.current;
    if (hold !== null && hold.dispatched && latchedRef.current === hold.modifiers) {
      commitLatch(MIRROR_NO_MODIFIERS);
    }
    stopHold();
  }, [commitLatch, stopHold]);

  const beginHold = useCallback(
    (usage: number) => {
      if (disabledRef.current || props.screenReader === true) return;
      // One hold at a time: an older one ends (and its spent latch clears)
      // before this one reads the latch.
      endHold();
      const hold: KeyHold = {
        usage,
        modifiers: latchedRef.current,
        repeat: null,
        dispatched: false,
      };
      holdRef.current = hold;
      hold.repeat = startKeyHoldRepeat({
        isStillWanted: () => !disabledRef.current,
        onRepeat: async (signal) => {
          hold.dispatched = true;
          repeatDispatchedRef.current = true;
          try {
            const outcome = await onPressRef.current(hold.usage, hold.modifiers, signal);
            return typeof outcome === "string" ? "stop" : "continue";
          } catch {
            return "stop";
          }
        },
        // A late answer must not end the hold that replaced this one.
        onEnd: () => {
          if (holdRef.current === hold) endHold();
        },
      });
    },
    [endHold, props.screenReader],
  );

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the running hold reads these refs; a disabled row must cancel it now, not next render
  useEffect(() => {
    disabledRef.current = props.disabled;
    onPressRef.current = props.onPress;
    // Losing the grant, stopping the share or an action in flight ends a hold.
    if (props.disabled) endHold();
  }, [endHold, props.disabled, props.onPress]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- AppState is outside React; leaving the foreground must cancel the hold
  useEffect(() => {
    const subscription = AppState.addEventListener("change", (state) => {
      if (state === "active") return;
      // A hold and the sticky modifiers are one cut-short gesture: neither
      // may survive the scene leaving `.active` (a panel over the app).
      endHold();
      commitLatch(MIRROR_NO_MODIFIERS);
    });
    return () => subscription.remove();
  }, [commitLatch, endHold]);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the hold's timer outlives React unless the strip's unmount clears it
  useEffect(() => () => stopHold(), [stopHold]);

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

  const pressIn = (entry: MirrorKey) => {
    // A new touch retires the last hold's suppression, even on a key that
    // never repeats, so a cancelled hold can't swallow the next tap.
    repeatDispatchedRef.current = false;
    if (entry.repeat) beginHold(entry.usage);
  };

  const pressKey = (usage: number) => {
    if (props.disabled) return;
    // The event carries the latch and the latch clears: one modifier, one key.
    const { modifiers } = takeMirrorModifiers(latchedRef.current);
    if (latchedRef.current !== MIRROR_NO_MODIFIERS) commitLatch(MIRROR_NO_MODIFIERS);
    void props.onPress(usage, modifiers);
  };

  const releaseKey = (usage: number) => {
    // A hold that already repeated owns the gesture: its release is not a tap.
    const repeated = repeatDispatchedRef.current;
    repeatDispatchedRef.current = false;
    if (!repeated) pressKey(usage);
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
      className="relative min-w-0 flex-row items-center"
    >
      <ScrollView
        horizontal
        bounces={false}
        showsHorizontalScrollIndicator={false}
        keyboardShouldPersistTaps="always"
        // The row is bounded by the strip's safe-area rect, never by its
        // content: without the shrink a long key set runs off the edge.
        style={{ flexGrow: 1, flexShrink: 1 }}
        onLayout={onScrollLayout}
        onContentSizeChange={onScrollContentSize}
        onScroll={onScrollOffset}
        scrollEventThrottle={16}
        // A sideways drag takes the row away from the key: the hold ends.
        onScrollBeginDrag={endHold}
        // The trailing pad gives the last key the fade's width back, so it is
        // never half-drawn under the edge; the floating rail's side gets its
        // own room so the first (or last) key can scroll out from under it.
        contentContainerStyle={{
          alignItems: "center",
          gap: 6,
          paddingLeft: Math.max(0, props.contentInset?.left ?? 0),
          paddingRight: EDGE_FADE_PAD + Math.max(0, props.contentInset?.right ?? 0),
        }}
      >
        {MIRROR_MODIFIER_KEYS.map((entry) => (
          <KeyButton
            key={entry.name}
            label={modifierLabels[entry.name]}
            glyph={MODIFIER_GLYPHS[entry.name]}
            hint={gt`Applies to the next key`}
            disabled={props.disabled}
            reduceMotion={reduceMotion}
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
                  reduceMotion={reduceMotion}
                  onPress={() => pressKey(entry.usage)}
                />
              ) : (
                <KeyButton
                  key={entry.name}
                  label={gt`Letter ${{ letter: entry.name.toUpperCase() }} key`}
                  glyph={entry.name.toUpperCase()}
                  value={entry.name.toUpperCase()}
                  disabled={props.disabled}
                  reduceMotion={reduceMotion}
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
            reduceMotion={reduceMotion}
            onPressIn={() => pressIn(entry)}
            onPressOut={entry.repeat ? endHold : undefined}
            onPress={() => releaseKey(entry.usage)}
          />
        ))}
        <StripDivider />
        {MIRROR_FUNCTION_KEYS.map((entry, index) => (
          <KeyButton
            key={entry.name}
            label={gt`F${{ number: index + 1 }} key`}
            glyph={`F${index + 1}`}
            value={`F${index + 1}`}
            disabled={props.disabled}
            reduceMotion={reduceMotion}
            onPress={() => pressKey(entry.usage)}
          />
        ))}
        {props.onPasteText !== undefined ? (
          <>
            <StripDivider />
            <KeyButton
              label={gt`Paste from clipboard`}
              glyph={gt`paste`}
              disabled={!pasteAvailable}
              reduceMotion={reduceMotion}
              onPress={paste}
            />
          </>
        ) : null}
      </ScrollView>
      {scrollEdges.showLeftFade ? (
        <View
          pointerEvents="none"
          accessibilityElementsHidden
          importantForAccessibility="no-hide-descendants"
          testID="mirror-key-strip-fade-left"
          style={{
            position: "absolute",
            top: 0,
            bottom: 0,
            left: Math.max(0, props.contentInset?.left ?? 0),
            width: EDGE_FADE_WIDTH,
            experimental_backgroundImage: `linear-gradient(to right, ${STRIP_SURFACE} 0%, transparent 100%)`,
          }}
          className="items-center justify-center"
        >
          <AppText className="text-xs text-[#8E8E93]">‹</AppText>
        </View>
      ) : null}
      {scrollEdges.showRightFade ? (
        <View
          pointerEvents="none"
          accessibilityElementsHidden
          importantForAccessibility="no-hide-descendants"
          testID="mirror-key-strip-fade-right"
          style={{
            position: "absolute",
            top: 0,
            bottom: 0,
            right: Math.max(0, props.contentInset?.right ?? 0),
            width: EDGE_FADE_WIDTH,
            experimental_backgroundImage: `linear-gradient(to right, transparent 0%, ${STRIP_SURFACE} 100%)`,
          }}
          className="items-center justify-center"
        >
          <AppText className="text-xs text-[#8E8E93]">›</AppText>
        </View>
      ) : null}
    </View>
  );
}
