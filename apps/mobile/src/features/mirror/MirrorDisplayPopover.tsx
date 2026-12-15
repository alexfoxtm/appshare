/**
 * The Display picker: one compact screens-only menu anchored to the Display
 * chip in the top bar (or beside the Duo rail), per the Ferry refinement.
 *
 * One menu on Galaxy Fold, iPhone and iPad; the Mac host keeps its native
 * controls. The card lists only the screens it owns (each Mac display with a
 * checkmark on the active one, or the default start action), with the
 * remembered display distinct via its "Last used" detail. There is no visible
 * heading and no close-button row: dismissal stays outside the card (outside
 * tap, Back, and the assistive escape gesture, all swallowed). The card keeps
 * window focus (no RN Modal), so the keyboard stays up while choosing.
 *
 * Displays preselect the Mac's remembered pick without ever sharing it
 * automatically.
 */

import { useGT } from "gt-react-native";
import { Pressable, ScrollView, View, type ViewStyle } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { OverlayPortal } from "../../components/ui/OverlayPortal";
import type { Sources } from "../../../modules/appshare-mirror/src/index.ts";

/**
 * The Ferry surface: the existing Mirror menu surface (#1C1D20, 1pt white at
 * 8%, corner radius 20, Android elevation 6, vertical padding 4). The row
 * metrics live on PickerRow below.
 */
const FERRY_SURFACE_STYLE: ViewStyle = {
  borderRadius: 20,
  backgroundColor: "#1C1D20",
  borderColor: "rgba(255,255,255,0.08)",
  borderWidth: 1,
  elevation: 6,
  overflow: "hidden",
};

export function MirrorDisplayPopover(props: {
  readonly cardStyle: ViewStyle;
  readonly sources: Sources;
  readonly currentDisplayId?: string;
  /**
   * The last display this Mac shared, for preselection only. The card marks
   * the remembered row active when nothing is shared yet; opening the card
   * never shares it automatically.
   */
  readonly rememberedDisplayId?: string;
  readonly unavailableNotice: string | null;
  /** While an action is in flight the rows refuse new taps (no stacking). */
  readonly disabled: boolean;
  readonly onShareScreen: (displayId?: string, label?: string) => void;
  readonly onClose: () => void;
}) {
  const gt = useGT();
  const lastUsedLabel = gt`Last used`;
  const startScreenMirrorLabel = gt`Start screen mirror`;

  const screen = props.sources.screen;
  /** Preselection only: the remembered pick never shares on its own. */
  const effectiveCurrentDisplayId = props.currentDisplayId ?? props.rememberedDisplayId;
  const displayNames = new Set(screen.displays.map((display) => display.name));
  const showDefaultScreenAction =
    screen.displays.length === 0 && screen.currentDisplayId === undefined;
  const screenRows =
    screen.offered && (screen.displays.length > 0 || showDefaultScreenAction)
      ? [
          ...(showDefaultScreenAction
            ? [
                <PickerRow
                  key="start-screen"
                  icon="play.fill"
                  text={startScreenMirrorLabel}
                  disabled={props.disabled}
                  onPress={() => props.onShareScreen()}
                />,
              ]
            : []),
          ...screen.displays.map((display) => {
            const selected = display.id === effectiveCurrentDisplayId;
            const sameName = screen.displays.filter((other) => other.name === display.name);
            let label = display.name;
            if (sameName.length > 1) {
              // Rank by ID across reorders, skipping numbers taken by supplied names.
              let remaining = sameName.filter((other) => other.id <= display.id).length;
              for (let n = 1; remaining > 0; n++) {
                label = `${n}. ${display.name}`;
                if (!displayNames.has(label)) remaining--;
              }
            }
            return (
              <PickerRow
                key={display.id}
                icon="desktopcomputer"
                text={label}
                detail={display.id === props.rememberedDisplayId ? lastUsedLabel : undefined}
                label={`${label}${selected ? ", selected" : ""}`}
                selected={selected}
                checked={selected}
                disabled={props.disabled}
                onPress={() => props.onShareScreen(display.id, label)}
              />
            );
          }),
        ]
      : [];

  return (
    <OverlayPortal>
      <GlassSurface
        glassEffectStyle="regular"
        role="menu"
        accessibilityLabel="Display options"
        onAccessibilityEscape={props.onClose}
        className="overflow-hidden rounded-[20px] border border-white/[0.08] bg-[#1C1D20]"
        style={[FERRY_SURFACE_STYLE, props.cardStyle]}
      >
        <ScrollView
          bounces={false}
          showsVerticalScrollIndicator={false}
          style={{ flexShrink: 1 }}
          contentContainerStyle={{ paddingVertical: 4 }}
        >
          {props.unavailableNotice ? (
            <AppText className="px-3 py-2 text-sm text-foreground-muted">
              {props.unavailableNotice}
            </AppText>
          ) : screenRows.length > 0 ? (
            <View>{screenRows}</View>
          ) : (
            <AppText className="px-3 py-2 text-sm text-foreground-muted">
              {gt`No screens are offered right now.`}
            </AppText>
          )}
        </ScrollView>
      </GlassSurface>
    </OverlayPortal>
  );
}

/**
 * One compact menu row: a leading icon, one line (plus an optional muted
 * detail), and a checkmark in a reserved trailing slot for the active choice.
 * The slot stays mounted when unchecked so the checkmark never shifts the
 * label. Without a press it is plain text, so a status can never read as an
 * action.
 */
function PickerRow(props: {
  readonly icon: AppSymbolName;
  readonly text: string;
  readonly detail?: string;
  readonly label?: string;
  readonly selected?: boolean;
  readonly checked?: boolean;
  readonly disabled?: boolean;
  readonly onPress?: () => void;
}) {
  const className = [
    "min-h-[44px] android:min-h-[48px] flex-row items-center gap-3 px-3 py-2",
    props.disabled ? "opacity-[0.38]" : props.onPress ? "active:bg-white/10" : "",
    props.selected ? "bg-white/5" : "",
  ].join(" ");
  const body = (
    <>
      <SymbolView name={props.icon} size={18} tintColorClassName="accent-foreground-muted" />
      <View className="min-w-0 flex-1">
        <AppText numberOfLines={1} className="text-[15px] font-t3-medium text-foreground">
          {props.text}
        </AppText>
        {props.detail ? (
          <AppText numberOfLines={1} className="text-xs text-foreground-muted">
            {props.detail}
          </AppText>
        ) : null}
      </View>
      <View className="w-4 shrink-0 items-center justify-center">
        {props.checked ? (
          <SymbolView name="checkmark" size={16} tintColorClassName="accent-primary" />
        ) : null}
      </View>
    </>
  );
  if (!props.onPress) {
    return (
      <View
        accessible
        accessibilityRole="text"
        accessibilityLabel={props.label ?? props.text}
        className={className}
      >
        {body}
      </View>
    );
  }
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={props.label ?? props.text}
      accessibilityState={{ selected: props.selected, disabled: props.disabled }}
      disabled={props.disabled}
      onPress={props.onPress}
      className={className}
    >
      {body}
    </Pressable>
  );
}
