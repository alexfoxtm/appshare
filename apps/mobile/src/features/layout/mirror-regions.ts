/**
 * The named regions of the Mirror phone layout, in VoiceOver reading order.
 *
 * A region is a landmark, not a control: it names the part of the screen a
 * person is in ("Picture", "Toolbar", ...) while the controls inside keep their
 * own accessibility elements. The labels stay short fixed tokens because they
 * are landmarks, not sentences built from screen state.
 */
export const MIRROR_PHONE_REGIONS = [
  "picture",
  "toolbar",
  "windows",
  "modifierKeys",
  "trackpad",
  "apps",
] as const;

export type MirrorPhoneRegion = (typeof MIRROR_PHONE_REGIONS)[number];

export const MIRROR_REGION_LABELS = {
  picture: "Picture",
  toolbar: "Toolbar",
  windows: "Windows",
  modifierKeys: "Modifier keys",
  trackpad: "Trackpad",
  apps: "Apps",
} as const satisfies Record<MirrorPhoneRegion, string>;

export function mirrorRegionLabel(region: MirrorPhoneRegion): string {
  return MIRROR_REGION_LABELS[region];
}

/**
 * Accessibility props for a region root. `summary` is the one React Native role
 * that describes a landmark rather than a control. A region that holds several
 * controls stays non-`accessible`, so they remain separate stops; only a
 * region that draws one surface passes `singleSurface` and becomes one element.
 */
export function mirrorRegionAccessibility(
  region: MirrorPhoneRegion,
  options: { readonly singleSurface?: boolean } = {},
) {
  return {
    accessibilityRole: "summary" as const,
    accessibilityLabel: mirrorRegionLabel(region),
    ...(options.singleSurface === true ? { accessible: true } : {}),
  };
}
