import type { ReactNode } from "react";
import type { ViewStyle } from "react-native";

import { AccessibilityRegion } from "../../native/accessibility-region";
import { mirrorRegionAccessibility, type MirrorPhoneRegion } from "./mirror-regions";

/**
 * One named region of the Mirror layout. The region names the part of the
 * screen while the controls inside keep their own accessibility elements.
 */
export function MirrorRegion(props: {
  readonly region: MirrorPhoneRegion;
  readonly style?: ViewStyle;
  readonly pointerEvents?: "auto" | "box-none" | "none";
  readonly testID?: string;
  readonly children?: ReactNode;
}) {
  return (
    <AccessibilityRegion
      {...mirrorRegionAccessibility(props.region)}
      pointerEvents={props.pointerEvents ?? "box-none"}
      testID={props.testID ?? `mirror-region-${props.region}`}
      style={props.style ?? { position: "absolute", left: 0, right: 0, top: 0, bottom: 0 }}
    >
      {props.children}
    </AccessibilityRegion>
  );
}
