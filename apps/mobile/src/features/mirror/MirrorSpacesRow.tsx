/**
 * Mirror Spaces row: the compact desktop strip inside the incumbent display
 * sheet (round 3/3).
 *
 * It draws only what native published: the host's ordered desktops, with the
 * current one marked. The marker never moves locally; a later host offer is
 * the only thing that can change it.
 *
 * A tap snapshots the displayed offer, desktop and opaque ownership identity
 * and hands the narrow request to `onSelect`, whose admission answer is the
 * only source of a stale note. A synchronous ref stops a second tap while the
 * first is pending, with no pending or success state. The native owner
 * re-authorizes at irreversible admission; this row never claims it did.
 * This lane wires no native input, so the row is absent unless a caller
 * passes a real capability, ownership and a receiver.
 *
 * Narrow windows scroll the strip rather than clip a chip or widen the
 * popover; keyboard and safe-area insets stay the incumbent popover's and
 * sheet's job.
 */

import { useGT } from "gt-react-native";
import { useRef, useState } from "react";
import { Platform, ScrollView, View } from "react-native";

import type { Spaces } from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { RowPressable } from "../../components/ui/RowPressable";
import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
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
}) {
  const gt = useGT();
  const staleNote = gt`The Mac’s desktops changed. Choose the desktop again.`;
  const sizing = useAndroidControlSizing();
  const chipSize = Platform.OS === "android" ? sizing.buttonSize : MIRROR_SPACE_CHIP_MIN_WIDTH;
  const [note, setNote] = useState<string | null>(null);
  const inFlight = useRef(false);
  const offer = validSpaces(props.spaces);
  const onSelect = props.onSelect;
  if (
    !canOfferSpaces(offer, props.canSelect) ||
    onSelect === undefined ||
    !isSpaceOwnership(props.ownership) ||
    offer === null
  ) {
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
        className="px-2 text-xs font-t3-bold uppercase text-foreground-muted"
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
              accessibilityState={{ checked: current, disabled: current }}
              disabled={current}
              onPress={() => {
                // Synchronous duplicate guard: no state, no pending UI.
                if (inFlight.current) return;
                const captured = captureSpace(offer, id, props.ownership);
                if (captured === null) return;
                inFlight.current = true;
                setNote(null);
                let admission: MirrorSpaceAdmission | Promise<MirrorSpaceAdmission>;
                try {
                  admission = onSelect(requestSpace(captured));
                } catch {
                  inFlight.current = false;
                  return;
                }
                void Promise.resolve(admission).then(
                  (answer) => {
                    inFlight.current = false;
                    // Only a returned stale gets a note; sent is dispatch
                    // only and unavailable is not an invented error.
                    setNote(showsStaleNote(answer) ? staleNote : null);
                  },
                  () => {
                    inFlight.current = false;
                  },
                );
              }}
              style={{ minWidth: chipSize, height: chipSize }}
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
              ) : null}
            </RowPressable>
          );
        })}
      </ScrollView>
      {note !== null ? (
        <AppText accessibilityLiveRegion="polite" className="px-2 text-xs text-foreground-muted">
          {note}
        </AppText>
      ) : null}
    </View>
  );
}
