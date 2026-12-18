import type { ReactNode } from "react";
import { ScopedTheme } from "uniwind";

import { Sheet } from "../../components/ui/Sheet";
import { getMobileUniwindThemeName } from "../../lib/mobileThemeRuntime";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import { MirrorDismissLayer } from "./MirrorChromeSurface";

/**
 * Where More opens: the anchored card over the stage, or, beside the system's
 * vertical bar, a system sheet the system keeps clear of the fold and the bar,
 * with its own standard dismissal.
 */
export function MirrorOverflowSurface(props: {
  readonly sheet: boolean;
  readonly title: string;
  /** The card's scrim: a sighted tap dismisses one level, as Back does. */
  readonly onDismiss: () => void;
  readonly onClose: () => void;
  readonly children: ReactNode;
}) {
  const { themeId } = useAppearancePreferences();
  if (!props.sheet) {
    return (
      <>
        <MirrorDismissLayer testID="mirror-menu-scrim" onDismiss={props.onDismiss} />
        {props.children}
      </>
    );
  }
  // The stage is always dark, and so is the sheet it opens.
  return (
    <ScopedTheme theme={getMobileUniwindThemeName(themeId, "dark")}>
      <Sheet title={props.title} onClose={props.onClose}>
        {props.children}
      </Sheet>
    </ScopedTheme>
  );
}
