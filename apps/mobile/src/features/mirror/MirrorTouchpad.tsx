/**
 * The Galaxy Flex control surface's touchpad: the lower page above the action
 * row. It forwards strokes to the mounted Mirror view, which keeps the grant,
 * the pointer and the button bookkeeping.
 */

import { useGT } from "gt-react-native";
import { useMemo, useState } from "react";
import { PanResponder, View, type GestureResponderEvent } from "react-native";

import { AppText } from "../../components/ui/AppText";
import type { MirrorRect } from "./mirrorLayout.ts";

export type MirrorTouchpadPhase = "begin" | "move" | "end" | "cancel";

function sampleFrom(event: GestureResponderEvent): {
  readonly time: number;
  readonly point: { readonly x: number; readonly y: number };
} {
  const stamp = event.nativeEvent.timestamp;
  return {
    time: (stamp > 0 ? stamp : Date.now()) / 1000,
    point: { x: event.nativeEvent.locationX, y: event.nativeEvent.locationY },
  };
}

export function MirrorTouchpad(props: {
  readonly rect: MirrorRect;
  /** Absent while no live view can take the pointer: the surface stays inert. */
  readonly forward:
    | ((
        phase: MirrorTouchpadPhase,
        time: number,
        width: number,
        point: { readonly x: number; readonly y: number },
      ) => void)
    | null;
  readonly disabled?: boolean;
}) {
  const gt = useGT();
  // The hint is an affordance, not chrome: the first touch retires it.
  const [used, setUsed] = useState(false);
  const forward = props.forward;
  const enabled = forward !== null && props.disabled !== true;
  const width = props.rect.width;
  const responder = useMemo(
    () =>
      PanResponder.create({
        onStartShouldSetPanResponder: () => enabled,
        onMoveShouldSetPanResponder: () => enabled,
        // The stroke is the surface's: no parent may take it back mid-drag.
        onPanResponderTerminationRequest: () => false,
        onPanResponderGrant: (event) => {
          setUsed(true);
          const sample = sampleFrom(event);
          forward?.("begin", sample.time, width, sample.point);
        },
        onPanResponderMove: (event) => {
          const sample = sampleFrom(event);
          forward?.("move", sample.time, width, sample.point);
        },
        onPanResponderRelease: (event) => {
          const sample = sampleFrom(event);
          forward?.("end", sample.time, width, sample.point);
        },
        onPanResponderTerminate: () =>
          forward?.("cancel", Date.now() / 1000, width, { x: 0, y: 0 }),
      }),
    [enabled, forward, width],
  );
  return (
    <View
      testID="mirror-touchpad"
      accessible
      accessibilityLabel={gt`Touchpad`}
      accessibilityHint={gt`Slide to move the Mac pointer, tap to click`}
      style={{
        position: "absolute",
        left: props.rect.x,
        top: props.rect.y,
        width: props.rect.width,
        height: props.rect.height,
      }}
      className="items-center justify-center"
      {...responder.panHandlers}
    >
      {used ? null : (
        <AppText
          accessibilityElementsHidden
          importantForAccessibility="no-hide-descendants"
          className="max-w-[280px] text-center text-sm text-[#8E8E93]"
        >
          {gt`Slide to move the pointer, tap to click`}
        </AppText>
      )}
    </View>
  );
}
