/**
 * Mirror Spaces row: the compact desktop strip inside the incumbent display
 * sheet (round 2/3).
 *
 * It draws only what native published: the host's ordered desktops, with the
 * current one marked. The row never pretends a switch happened: the current
 * marker moves only when a later host offer says so.
 *
 * A tap snapshots the displayed offer, desktop and opaque ownership identity
 * and hands the narrow request to `onSelect`. The native owner re-authorizes
 * at admission; this row makes no live-revalidation claim and shows no
 * success, stale or pending state of its own. This lane wires no native
 * input, so the row is absent unless a caller passes a real capability,
 * ownership and a receiver.
 *
 * Narrow windows scroll the strip rather than clip a chip or widen the
 * popover; keyboard and safe-area insets stay the incumbent popover's and
 * sheet's job.
 */

import { ScrollView, View } from "react-native";

import type { Spaces } from "../../../modules/appshare-mirror/src/index.ts";
import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { RowPressable } from "../../components/ui/RowPressable";
import {
  MIRROR_SPACE_CHIP_GAP,
  MIRROR_SPACE_CHIP_MIN_WIDTH,
  canOfferSpaces,
  captureSpace,
  isSpaceOwnership,
  requestSpace,
  spaceNumber,
  spacesRowLayout,
  validSpaces,
  type MirrorSpaceRequest,
} from "./mirrorSpaces.ts";

export function MirrorSpacesRow(props: {
  readonly spaces: Spaces | undefined;
  /** Native capability for this exact session; the row hides without it. */
  readonly canSelect: boolean | undefined;
  /** Opaque native ownership identity; the row hides without it. */
  readonly ownership: string | undefined;
  /** Owner-bound handoff; the row hides when nothing can receive it. */
  readonly onSelect: ((request: MirrorSpaceRequest) => void) | undefined;
  /** Row width inside the popover; the strip scrolls when it is narrow. */
  readonly availableWidth: number;
}) {
  const offer = validSpaces(props.spaces);
  if (
    !canOfferSpaces(offer, props.canSelect) ||
    props.onSelect === undefined ||
    !isSpaceOwnership(props.ownership) ||
    offer === null
  ) {
    return null;
  }
  const layout = spacesRowLayout({ availableWidth: props.availableWidth, count: offer.ids.length });
  return (
    <View className="gap-2">
      <AppText
        accessibilityRole="header"
        className="px-2 text-xs font-t3-bold uppercase text-foreground-muted"
      >
        Spaces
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
              accessibilityRole="button"
              accessibilityLabel={`Space ${number ?? "?"}${current ? ", current" : ""}`}
              accessibilityHint={current ? undefined : "Shows this desktop on the Mac"}
              accessibilityState={{ selected: current, disabled: current }}
              disabled={current}
              onPress={() => {
                const captured = captureSpace(offer, id, props.ownership);
                if (captured !== null) props.onSelect?.(requestSpace(captured));
              }}
              style={{
                minWidth: MIRROR_SPACE_CHIP_MIN_WIDTH,
                height: MIRROR_SPACE_CHIP_MIN_WIDTH,
              }}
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
    </View>
  );
}
