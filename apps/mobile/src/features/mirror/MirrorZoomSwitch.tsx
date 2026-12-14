/**
 * The Mirror stage's one zoom choice: a compact Fit/Fill switch.
 *
 * Fit returns the picture to the whole frame (bars where the shapes differ);
 * Fill grows it until the pane is covered (its edges may crop). Exactly one
 * option is selected at all times, derived from the viewport by the stage:
 * Fill once the picture covers the pane, Fit while a letterbox band remains.
 * There is no trigger, no second menu and no repeat of the same command in
 * the capsule: this switch is the whole zoom surface.
 *
 * Every command runs on the mounted picture through the view's own local
 * viewport methods (`fit`, `fill`): nothing here reaches the Mac. The stage
 * owns eligibility, ownership guards and the chrome holds; this component
 * only draws the choice and reports presses.
 *
 * Each option keeps the 44 pt / 48 dp target. Hardware-keyboard focus holds
 * the chrome up until the last option blurs or this switch unmounts.
 */

import { useGT } from "gt-react-native";
import { useEffect, useRef, useState } from "react";
import { Pressable, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { newCapsuleHoldOwner, type ChromeHoldOwner } from "./mirrorChromePolicy.ts";
import type { MirrorZoomMode } from "./mirrorZoomMode.ts";

/** The capsule's target rule: 44 pt on iOS, 48 dp on Android, in both axes. */
const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

/** One option's identity in the focus bookkeeping. */
type OptionFocus = {
  readonly onFocus: () => void;
  readonly onBlur: () => void;
};

export function MirrorZoomSwitch(props: {
  /** The one selected option; the stage derives it from the viewport. */
  readonly mode: MirrorZoomMode;
  /** The Fit option's full name: "Fit screen" or "Fit window". */
  readonly fitLabel: string;
  readonly fitHint: string;
  readonly fillHint: string;
  /** A share action or teardown is in flight; both options refuse new taps. */
  readonly disabled: boolean;
  /** Fill cannot change anything (the picture already fits a same-shape pane). */
  readonly fillDisabled: boolean;
  /**
   * The stage's focus hold. It is independent of any open card: a focused
   * option must not tuck away under the person using a keyboard.
   */
  readonly chrome?:
    | {
        readonly hold: (key: "focus", on: boolean, owner?: ChromeHoldOwner) => void;
      }
    | undefined;
  readonly onSelect: (mode: MirrorZoomMode) => void;
}) {
  const gt = useGT();
  /** This switch instance's identity; a retired switch never releases its successor. */
  const [holdOwner] = useState(newCapsuleHoldOwner);
  const focused = useRef(new Set<MirrorZoomMode>());
  const chromeRef = useRef(props.chrome);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- unmount cleanup must call the current hold setter, not this render's
  useEffect(() => {
    chromeRef.current = props.chrome;
  }, [props.chrome]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the unmount cleanup releases only the focus hold this switch owns
  useEffect(
    () => () => {
      if (focused.current.size === 0) return;
      focused.current.clear();
      chromeRef.current?.hold("focus", false, holdOwner);
    },
    [holdOwner],
  );
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a disabled focused option may never blur; release its hold
  useEffect(() => {
    if (!props.fillDisabled || !focused.current.delete("fill")) return;
    if (focused.current.size === 0) chromeRef.current?.hold("focus", false, holdOwner);
  }, [props.fillDisabled, holdOwner]);
  const focus = (mode: MirrorZoomMode): OptionFocus => ({
    onFocus: () => {
      focused.current.add(mode);
      chromeRef.current?.hold("focus", true, holdOwner);
    },
    onBlur: () => {
      focused.current.delete(mode);
      if (focused.current.size === 0) chromeRef.current?.hold("focus", false, holdOwner);
    },
  });
  return (
    <View
      accessibilityRole="radiogroup"
      accessibilityLabel={gt`Zoom`}
      className="shrink-0 flex-row items-center rounded-full bg-secondary p-0.5"
    >
      <ZoomOption
        text={gt`Fit`}
        label={props.fitLabel}
        hint={props.fitHint}
        selected={props.mode === "fit"}
        disabled={props.disabled}
        focus={focus("fit")}
        onPress={() => props.onSelect("fit")}
      />
      <ZoomOption
        text={gt`Fill`}
        label={gt`Fill`}
        hint={props.fillHint}
        selected={props.mode === "fill"}
        disabled={props.disabled || props.fillDisabled}
        focus={focus("fill")}
        onPress={() => props.onSelect("fill")}
      />
    </View>
  );
}

/** One option: a 44/48 target, a short word, and its selected state. */
function ZoomOption(props: {
  readonly text: string;
  readonly label: string;
  readonly hint: string;
  readonly selected: boolean;
  readonly disabled: boolean;
  readonly focus: OptionFocus;
  readonly onPress: () => void;
}) {
  return (
    <Pressable
      accessibilityRole="radio"
      accessibilityLabel={props.label}
      accessibilityHint={props.hint}
      accessibilityState={{ checked: props.selected, disabled: props.disabled }}
      disabled={props.disabled}
      onPress={props.onPress}
      onFocus={props.focus.onFocus}
      onBlur={props.focus.onBlur}
      className={[
        "items-center justify-center rounded-full px-2.5",
        HIT_TARGET,
        props.selected ? "bg-primary" : "bg-transparent",
        props.disabled ? "opacity-40" : "active:opacity-70",
      ].join(" ")}
    >
      <AppText
        numberOfLines={1}
        className={`text-sm font-t3-medium ${
          props.selected ? "text-primary-foreground" : "text-secondary-foreground"
        }`}
      >
        {props.text}
      </AppText>
    </Pressable>
  );
}
