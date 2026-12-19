/**
 * The crop minimap: while the picture is cropped, a small map of the whole
 * frame with the on-screen part marked. A hint, never a control, so it takes
 * no touches and stays out of the accessibility focus order's actions while
 * still naming what it shows.
 */

import { useGT } from "gt-react-native";
import { Platform, View } from "react-native";

import type { Rect } from "../../../modules/appshare-mirror/src/types.ts";
import type { MirrorRect } from "./mirrorLayout.ts";
import { cropMapHint, cropMapWindow } from "./mirrorCropGeometry.ts";

export function MirrorCropMap(props: {
  readonly rect: MirrorRect;
  readonly visible: Rect;
  /** The live input mode: one finger pans only in Direct Touch. */
  readonly inputMode?: "directTouch" | "touchpad";
}) {
  const gt = useGT();
  const window = cropMapWindow({ map: props.rect, visible: props.visible });
  const hint = cropMapHint({
    platform: Platform.OS,
    ...(props.inputMode !== undefined ? { inputMode: props.inputMode } : {}),
  });
  return (
    <View
      accessible
      accessibilityRole="image"
      accessibilityLabel={gt`Part of the picture is off screen`}
      accessibilityHint={
        hint === "drag"
          ? gt`Drag the picture to pan`
          : hint === "twoFingers"
            ? gt`Move two fingers to pan the picture`
            : undefined
      }
      pointerEvents="none"
      style={{
        position: "absolute",
        left: props.rect.x,
        top: props.rect.y,
        width: props.rect.width,
        height: props.rect.height,
      }}
      className="overflow-hidden rounded-[6px] border border-white/25 bg-black/45"
    >
      <View
        style={{
          position: "absolute",
          left: window.x,
          top: window.y,
          width: window.width,
          height: window.height,
        }}
        className="rounded-[2px] border border-white/80 bg-white/20"
      />
    </View>
  );
}
