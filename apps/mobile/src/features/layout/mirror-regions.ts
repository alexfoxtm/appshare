/**
 * The named Mirror phone regions, in the order the stage draws them. A region
 * is a container, not a control: VoiceOver speaks its name on entry while the
 * controls inside keep their own elements. Short fixed labels name a part of
 * the screen, never state.
 */

import { msg } from "gt-react-native";

import { m } from "../../i18n/messages";

export const MIRROR_PHONE_REGIONS = [
  "toolbar",
  "modifierKeys",
  "picture",
  "trackpad",
  "windows",
  "apps",
] as const;

export type MirrorPhoneRegion = (typeof MIRROR_PHONE_REGIONS)[number];

export const MIRROR_REGION_MESSAGES = {
  picture: msg("Picture"),
  toolbar: msg("Toolbar"),
  windows: msg("Windows"),
  modifierKeys: msg("Modifier keys"),
  trackpad: msg("Trackpad"),
  apps: msg("Apps"),
} as const satisfies Record<MirrorPhoneRegion, string>;

export function mirrorRegionLabel(region: MirrorPhoneRegion): string {
  return m(MIRROR_REGION_MESSAGES[region]);
}

/**
 * Accessibility props for a region root. The root stays a non-element: no
 * `accessible`, so iOS keeps the controls inside as separate stops. On iOS,
 * VoiceOver speaks a container label on entry only for a semantic group;
 * landmarks are for web content and tvOS.
 */
export function mirrorRegionAccessibility(region: MirrorPhoneRegion) {
  return {
    accessibilityLabel: mirrorRegionLabel(region),
    accessibilityContainerType: "semanticGroup" as const,
  };
}
