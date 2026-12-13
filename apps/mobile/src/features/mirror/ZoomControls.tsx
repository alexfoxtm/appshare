/**
 * Local zoom options for the Mirror stage.
 *
 * Collapsed it is one compact pill that names the current magnification.
 * Open it keeps the same first control (so an assistive focus survives the
 * change) and adds the bounded commands: zoom out, zoom in, Fit and Fill.
 *
 * Every command runs on the mounted picture through the view's own local
 * viewport methods (`zoomBy`, `fit`, `fill`): nothing here reaches the Mac.
 * Fill is a native command that resolves its own cover, never a value
 * computed in JS. The stage owns eligibility, ownership guards, the opening
 * identity and the chrome holds; this component only draws and reports
 * presses.
 *
 * The open card is bounded by the stage: its Close header stays first and
 * always reachable, and the command chips scroll inside whatever height is
 * left instead of growing over the capsule. Every target is at least the
 * 44 pt / 48 dp rule, and hardware-keyboard focus holds the chrome up until
 * the last control blurs or this card unmounts.
 */

import { useGT } from "gt-react-native";
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { Platform, Pressable, ScrollView, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { MOBILE_SHAPE } from "../../lib/designTokens";
import { newCapsuleHoldOwner, type ChromeHoldOwner } from "./mirrorChromePolicy.ts";

/** The capsule's target rule: 44 pt on iOS, 48 dp on Android. */
const HIT_TARGET_SIZE = Platform.OS === "android" ? 48 : 44;
const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

// The header and the largest single-line chip both scale. The chip has a
// 1 pt border and the card keeps two borders, 16 pt padding and an 8 pt gap.
export function zoomPanelMinHeight(lineHeight: number, fontScale: number): number {
  const line = Math.ceil(lineHeight * Math.max(1, fontScale));
  return Math.max(HIT_TARGET_SIZE, line) + Math.max(HIT_TARGET_SIZE, line + 2) + 26;
}

/** The trigger instance, its open state and whether it may begin an opening. */
export type ZoomTrigger = {
  /** Identity of one uninterrupted open/enabled state. */
  readonly token: object;
  readonly open: boolean;
  readonly enabled: boolean;
};

/**
 * Focus bookkeeping for one hold owner. Each mounted control is a token: a
 * callback retained past its unmount carries a token no longer in the
 * mounted set, so it cannot re-hold an owner nothing can release.
 */
type FocusProps = {
  readonly onFocus: (token: object) => void;
  readonly onBlur: (token: object) => void;
  readonly onMount: (token: object) => void;
  readonly onUnmount: (token: object) => void;
};

export function ZoomControls(props: {
  readonly open: boolean;
  /** The stage's cap; the card never draws wider than its slot. */
  readonly maxWidth: number;
  /** Height the stage can give the open card; absent leaves it unbounded. */
  readonly maxHeight?: number | undefined;
  /** Compact percent for the pill; absent before the first viewport. */
  readonly percent?: string | undefined;
  /** Full state line for the open card ("Fit", "150%", "Maximum zoom, 500%"). */
  readonly value?: string | undefined;
  readonly canZoomIn: boolean;
  readonly canZoomOut: boolean;
  readonly fitAvailable: boolean;
  readonly fitLabel: string;
  readonly fitHint: string;
  readonly fillAvailable: boolean;
  /** A share action or teardown is in flight; the commands refuse new taps. */
  readonly disabled: boolean;
  /**
   * The stage's focus hold. It is independent of the open-panel hold: a
   * focused pill must not tuck away under the person using a keyboard.
   */
  readonly chrome?:
    | {
        readonly hold: (key: "focus", on: boolean, owner?: ChromeHoldOwner) => void;
      }
    | undefined;
  /** Draws inside the capsule row instead of its own card: chips share the capsule. */
  readonly embedded?: boolean;
  /** Reports the mounted trigger, or null when it is withdrawn. */
  readonly onTrigger?: ((trigger: ZoomTrigger | null) => void) | undefined;
  /** `wasOpen` is the state the press was drawn in, not the delivered one. */
  readonly onToggle: (trigger: object, wasOpen: boolean) => void;
  readonly onZoomIn: () => void;
  readonly onZoomOut: () => void;
  readonly onFit: () => void;
  readonly onFill: () => void;
}) {
  const gt = useGT();
  const fillHint = gt`Fills the view with the picture`;
  /** This card instance's identity; a retired card never releases its successor. */
  const [holdOwner] = useState(newCapsuleHoldOwner);
  const focused = useRef(new Set<object>());
  /** Controls mounted now; a late focus from a removed one is ignored. */
  const mounted = useRef(new Set<object>());
  /** The toggle's own lifetime; the chips allocate one each. */
  const toggleKey = props.open ? "close" : props.disabled ? "busy" : "zoom";
  const toggleToken = useMemo(() => ({ key: toggleKey }), [toggleKey]);
  const chromeRef = useRef(props.chrome);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- unmount cleanup must call the current hold setter, not this render's
  useEffect(() => {
    chromeRef.current = props.chrome;
  }, [props.chrome]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the unmount cleanup releases only the focus hold this card owns
  useEffect(
    () => () => {
      if (focused.current.size === 0) return;
      focused.current.clear();
      chromeRef.current?.hold("focus", false, holdOwner);
    },
    [holdOwner],
  );
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the mounted set fences late focus from a withdrawn trigger
  useLayoutEffect(() => {
    mounted.current.add(toggleToken);
    return () => {
      mounted.current.delete(toggleToken);
      if (focused.current.delete(toggleToken) && focused.current.size === 0) {
        chromeRef.current?.hold("focus", false, holdOwner);
      }
    };
  }, [toggleToken, holdOwner]);
  const focus = (): FocusProps => ({
    onFocus: (token) => {
      // A retained callback from an unmounted control must not re-hold an
      // owner no mounted control can release.
      if (!mounted.current.has(token)) return;
      focused.current.add(token);
      chromeRef.current?.hold("focus", true, holdOwner);
    },
    onBlur: (token) => {
      focused.current.delete(token);
      if (focused.current.size === 0) chromeRef.current?.hold("focus", false, holdOwner);
    },
    onMount: (token) => mounted.current.add(token),
    onUnmount: (token) => {
      mounted.current.delete(token);
      if (!focused.current.delete(token)) return;
      if (focused.current.size === 0) chromeRef.current?.hold("focus", false, holdOwner);
    },
  });
  // Closing stays possible while the commands are disabled: a pinch or a
  // teardown must never trap the card open.
  const toggleDisabled = !props.open && props.disabled;
  // A late press from the previous collapsed interval cannot reopen the
  // card after Close or a pinch. The focus target itself stays mounted.
  const triggerToken = useMemo(
    () => ({ open: props.open, enabled: !toggleDisabled }),
    [props.open, toggleDisabled],
  );
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the stage must see the trigger only while this instance can act
  useLayoutEffect(() => {
    props.onTrigger?.({ token: triggerToken, ...triggerToken });
    return () => props.onTrigger?.(null);
  }, [props.onTrigger, triggerToken]);
  const stateText = props.open ? props.value : props.percent;
  const toggleFocus = focus();
  const chips = (
    <>
      <ZoomChip
        label={gt`Zoom out`}
        icon="minus"
        disabled={props.disabled || !props.canZoomOut}
        onPress={props.onZoomOut}
        focus={focus()}
      />
      <ZoomChip
        label={gt`Zoom in`}
        icon="plus"
        disabled={props.disabled || !props.canZoomIn}
        onPress={props.onZoomIn}
        focus={focus()}
      />
      {props.fitAvailable ? (
        <ZoomChip
          label={props.fitLabel}
          hint={props.fitHint}
          text={gt`Fit`}
          disabled={props.disabled}
          onPress={props.onFit}
          focus={focus()}
        />
      ) : null}
      {props.fillAvailable ? (
        <ZoomChip
          label={gt`Fill`}
          hint={fillHint}
          text={gt`Fill`}
          disabled={props.disabled}
          onPress={props.onFill}
          focus={focus()}
        />
      ) : null}
    </>
  );
  const embedded = props.embedded === true;
  const trigger = (
    <Pressable
      key={toggleKey}
      accessibilityRole="button"
      accessibilityLabel={props.open ? gt`Close zoom options` : gt`Zoom`}
      accessibilityHint={props.open ? undefined : gt`Opens zoom options`}
      accessibilityValue={stateText ? { text: stateText } : undefined}
      accessibilityState={{ disabled: toggleDisabled, expanded: props.open }}
      disabled={toggleDisabled}
      onPress={() => props.onToggle(triggerToken, props.open)}
      onFocus={() => toggleFocus.onFocus(toggleToken)}
      onBlur={() => toggleFocus.onBlur(toggleToken)}
      className={[
        "flex-row items-center gap-1.5 rounded-full",
        HIT_TARGET,
        props.open
          ? embedded
            ? "justify-between self-stretch bg-secondary px-3"
            : "justify-between self-stretch bg-screen px-3"
          : embedded
            ? "justify-center bg-secondary px-3"
            : "justify-center border border-border bg-screen px-3",
        toggleDisabled ? "opacity-40" : "",
      ].join(" ")}
    >
      <SymbolView
        name="magnifyingglass"
        size={18}
        tintColorClassName={embedded ? "accent-secondary-foreground" : "accent-foreground"}
      />
      <AppText
        numberOfLines={1}
        className={`shrink text-sm font-t3-medium ${
          embedded ? "text-secondary-foreground" : "text-foreground"
        } ${props.open ? "flex-1 text-left" : ""}`}
      >
        {stateText ?? gt`Zoom`}
      </AppText>
      {props.open ? (
        <SymbolView
          name="xmark"
          size={16}
          tintColorClassName={embedded ? "accent-secondary-foreground" : "accent-foreground"}
        />
      ) : null}
    </Pressable>
  );
  // Embedded and closed: the trigger is one chip in the capsule's row.
  if (embedded && !props.open) return trigger;
  return (
    <View
      style={
        props.open
          ? {
              maxWidth: props.maxWidth,
              maxHeight: props.maxHeight,
              borderRadius: embedded ? undefined : MOBILE_SHAPE.glass,
            }
          : { maxWidth: props.maxWidth }
      }
      className={
        props.open
          ? embedded
            ? "basis-full items-stretch gap-2"
            : "items-stretch gap-2 border border-border bg-screen p-2"
          : "items-center"
      }
    >
      {trigger}
      {props.open ? (
        props.maxHeight === undefined ? (
          <View className="flex-row flex-wrap items-center justify-center gap-2">{chips}</View>
        ) : (
          <ScrollView
            style={{ flexGrow: 0, flexShrink: 1 }}
            contentContainerStyle={{
              flexDirection: "row",
              flexWrap: "wrap",
              alignItems: "center",
              justifyContent: "center",
              gap: 8,
            }}
            bounces={false}
            showsVerticalScrollIndicator={false}
            keyboardShouldPersistTaps="handled"
          >
            {chips}
          </ScrollView>
        )
      ) : null}
    </View>
  );
}

/** One command chip: a 44/48 target, an icon or a short word, never an unlabeled one. */
function ZoomChip(props: {
  readonly label: string;
  readonly hint?: string | undefined;
  readonly icon?: "minus" | "plus" | undefined;
  readonly text?: string | undefined;
  readonly disabled: boolean;
  readonly onPress: () => void;
  readonly focus: FocusProps;
}) {
  /** This chip's mounted lifetime; a retained callback keeps the old token. */
  const [token] = useState<object>(() => ({}));
  const focusRef = useRef(props.focus);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the unmount cleanup must release the latest focus hold, not this render's
  useEffect(() => {
    focusRef.current = props.focus;
  }, [props.focus]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a chip's mounted lifetime fences late focus and releases its hold
  useLayoutEffect(() => {
    focusRef.current.onMount(token);
    return () => focusRef.current.onUnmount(token);
  }, [token]);
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={props.label}
      accessibilityHint={props.hint}
      accessibilityState={{ disabled: props.disabled }}
      disabled={props.disabled}
      onPress={props.onPress}
      onFocus={() => props.focus.onFocus(token)}
      onBlur={() => props.focus.onBlur(token)}
      style={{ maxWidth: "100%" }}
      className={`flex-row items-center justify-center gap-1.5 rounded-full border border-border bg-card px-4 ${HIT_TARGET} ${
        props.disabled ? "opacity-40" : ""
      }`}
    >
      {props.icon ? (
        <SymbolView name={props.icon} size={16} tintColorClassName="accent-foreground" />
      ) : null}
      {props.text ? (
        <AppText numberOfLines={1} className="shrink text-sm font-t3-medium text-foreground">
          {props.text}
        </AppText>
      ) : null}
    </Pressable>
  );
}
