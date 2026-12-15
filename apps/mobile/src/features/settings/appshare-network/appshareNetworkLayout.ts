/**
 * Padding for the AppShare Network settings page.
 *
 * The Galaxy cover display puts rounded edges and a camera rail on the right,
 * so the right inset is honoured exactly like the left one instead of being
 * folded into one horizontal padding.
 */
export interface AppShareNetworkInsets {
  readonly top: number;
  readonly bottom: number;
  readonly left: number;
  readonly right: number;
}

export const APPSHARE_SETTINGS_MIN_HORIZONTAL_INSET = 20;

export function appShareNetworkContentPadding(insets: AppShareNetworkInsets, clearance = 0) {
  return {
    paddingTop: 16,
    paddingBottom: Math.max(insets.bottom, 18) + 18 + clearance,
    paddingLeft: Math.max(insets.left, APPSHARE_SETTINGS_MIN_HORIZONTAL_INSET),
    paddingRight: Math.max(insets.right, APPSHARE_SETTINGS_MIN_HORIZONTAL_INSET),
  } as const;
}
