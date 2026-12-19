/**
 * Mirror Spaces row: the compact desktop strip inside the incumbent display sheet. It draws only
 * what native published (ordered desktops, the current one marked) and the marker never moves
 * locally; a tap hands the narrow request to `onSelect`, whose answer is the only stale note.
 * A synchronous ref stops a second tap while the first is pending. Narrow windows scroll.
 */

import { msg, useGT } from "gt-react-native";
import { useRef, useState } from "react";
import { ActivityIndicator, Platform, ScrollView, View } from "react-native";

import type { Spaces } from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { RowPressable } from "../../components/ui/RowPressable";
import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
import { m } from "../../i18n/messages";
import {
  MIRROR_SPACE_CHIP_GAP,
  MIRROR_SPACE_CHIP_MIN_WIDTH,
  canOfferSpaces,
  captureSpace,
  isSpaceOwnership,
  requestSpace,
  showsStaleNote,
  spaceNumber,
  spacesRowLayout,
  validSpaces,
  type MirrorSpaceAdmission,
  type MirrorSpaceRequest,
} from "./mirrorSpaces.ts";

const STALE_NOTE = msg`The Mac’s desktops changed. Choose the desktop again.`;

/** The menu platter is Material on Android and the fixed dark surface on iOS. */
const MENU_BODY = Platform.OS === "android" ? "text-foreground-muted" : "text-[#BFC1C7]";

export function MirrorSpacesRow(props: {
  readonly spaces: Spaces | undefined;
  /** Native capability for this exact session; the row hides without it. */
  readonly canSelect: boolean | undefined;
  /** Opaque native ownership identity; the row hides without it. */
  readonly ownership: string | undefined;
  /** Owner-bound handoff; the row hides when nothing can receive it. */
  readonly onSelect:
    | ((request: MirrorSpaceRequest) => MirrorSpaceAdmission | Promise<MirrorSpaceAdmission>)
    | undefined;
  /** Row width inside the popover; the strip scrolls when it is narrow. */
  readonly availableWidth: number;
  /**
   * The desktop a switch of ours is leaving for. The Mac listed it, so the
   * row stays, marks it and takes no taps until the new desktop is drawn.
   */
  readonly switching?: string;
}) {
  const gt = useGT();
  const sizing = useAndroidControlSizing();
  const chipSize = Platform.OS === "android" ? sizing.buttonSize : MIRROR_SPACE_CHIP_MIN_WIDTH;
  const [note, setNote] = useState<string | null>(null);
  const inFlight = useRef(false);
  const offer = validSpaces(props.spaces);
  const onSelect = props.onSelect;
  const switching =
    props.switching !== undefined && offer !== null && offer.ids.includes(props.switching)
      ? props.switching
      : null;
  const selectable =
    canOfferSpaces(offer, props.canSelect) &&
    onSelect !== undefined &&
    isSpaceOwnership(props.ownership);
  if (offer === null || (!selectable && switching === null)) {
    return null;
  }
  const layout = spacesRowLayout({
    availableWidth: props.availableWidth,
    count: offer.ids.length,
    chipWidth: chipSize,
  });
  return (
    <View accessibilityRole="radiogroup" accessibilityLabel={gt`Spaces`} className="gap-2">
      <AppText
        accessibilityRole="header"
        className={`px-2 text-xs font-t3-bold uppercase ${MENU_BODY}`}
      >
        {gt`Spaces`}
      </AppText>
      <ScrollView
        horizontal
        showsHorizontalScrollIndicator={layout.scrolls}
        contentContainerStyle={{
          gap: MIRROR_SPACE_CHIP_GAP,
          paddingHorizontal: 8,
        }}
      >
        {offer.ids.map((id) => {
          const current = id === offer.current;
          const switchingHere = id === switching;
          const number = spaceNumber(offer, id);
          return (
            <RowPressable
              key={id}
              accessibilityRole="radio"
              accessibilityLabel={
                current
                  ? gt`Space ${{ number: number ?? "?" }}, current`
                  : gt`Space ${{ number: number ?? "?" }}`
              }
              accessibilityHint={current ? undefined : gt`Shows this desktop on the Mac`}
              accessibilityState={{
                checked: current,
                disabled: current || switching !== null,
                busy: switchingHere,
              }}
              disabled={current || switching !== null}
              onPress={() => {
                // A switch already runs: nothing may be sent from this row
                // until the Mac's next offer settles it.
                if (switching !== null) return;
                // Synchronous duplicate guard: no state, no pending UI.
                if (inFlight.current) return;
                const captured = captureSpace(offer, id, props.ownership);
                if (captured === null) return;
                inFlight.current = true;
                setNote(null);
                let admission: MirrorSpaceAdmission | Promise<MirrorSpaceAdmission>;
                try {
                  admission = onSelect!(requestSpace(captured));
                } catch {
                  inFlight.current = false;
                  return;
                }
                void Promise.resolve(admission).then(
                  (answer) => {
                    inFlight.current = false;
                    // Only a returned stale gets a note; sent is dispatch
                    // only and unavailable is not an invented error.
                    setNote(showsStaleNote(answer) ? m(STALE_NOTE) : null);
                  },
                  () => {
                    inFlight.current = false;
                  },
                );
              }}
              style={{ minWidth: chipSize, minHeight: chipSize }}
              className={
                current
                  ? "flex-row items-center justify-center gap-1 rounded-full bg-primary px-3"
                  : "flex-row items-center justify-center rounded-full bg-secondary px-3"
              }
            >
              <AppText
                className={
                  current
                    ? "text-sm font-t3-bold text-primary-foreground"
                    : "text-sm font-t3-medium text-secondary-foreground"
                }
              >
                {number ?? "?"}
              </AppText>
              {current ? (
                <SymbolView
                  name="checkmark"
                  size={14}
                  tintColorClassName="accent-primary-foreground"
                />
              ) : switchingHere ? (
                <ActivityIndicator size="small" />
              ) : null}
            </RowPressable>
          );
        })}
      </ScrollView>
      {note !== null ? (
        <AppText accessibilityLiveRegion="polite" className={`px-2 text-xs ${MENU_BODY}`}>
          {note}
        </AppText>
      ) : null}
    </View>
  );
}
