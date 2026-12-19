/**
 * Display and More → Window share the same surface and opening lifetime.
 * Android presents the list in T3's native sheet with grouped list rows, so
 * TalkBack order, press states and dismissal are the platform's own; iOS keeps
 * the anchored card. A window request opens the stage's chooser over the
 * picture. The screen list never shares the remembered display on open.
 */

import { useGT } from "gt-react-native";
import { useRef, useState, type ElementRef, type Ref } from "react";
import { Platform, Pressable, ScrollView, View, type ViewStyle } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { ListChoiceRow } from "../../components/ui/ListChoiceRow";
import { ListRowLayout } from "../../components/ui/ListRowLayout";
import { ListSection } from "../../components/ui/ListSection";
import { OverlayPortal } from "../../components/ui/OverlayPortal";
import { RowPressable } from "../../components/ui/RowPressable";
import { Sheet } from "../../components/ui/Sheet";
import type { Sources } from "../../../modules/appshare-mirror/src/index.ts";

/** The Mac's virtual display that takes this device's shape, when it offers one. */
const MATCHED_DISPLAY_ID = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231";

type MirrorDisplayPopoverProps = {
  readonly onlyDisplay?: boolean | undefined;
  readonly onOnlyDisplay?: (enabled: boolean) => Promise<void>;
  readonly picker: "screens" | "windows";
  readonly cardStyle: ViewStyle;
  readonly sources: Sources;
  readonly currentDisplayId?: string;
  /**
   * The last display this Mac shared, for preselection only. The surface marks
   * the remembered row active when nothing is shared yet; opening it never
   * shares that display automatically.
   */
  readonly rememberedDisplayId?: string;
  readonly currentWindowLabel: string | null;
  readonly unavailableNotice: string | null;
  readonly displayNotice?: string | null;
  /** While an action is in flight the rows refuse new taps (no stacking). */
  readonly disabled: boolean;
  readonly onShareScreen: (displayId?: string, label?: string) => void;
  readonly onRequestWindow: (() => void) | null;
  readonly onClose: () => void;
};

export function MirrorDisplayPopover(props: MirrorDisplayPopoverProps) {
  return Platform.OS === "android" ? (
    <MirrorDisplaySheet {...props} />
  ) : (
    <MirrorDisplayCard {...props} />
  );
}

/** One row the Display surface draws, from Mac displays or an action. */
type DisplayRowModel = {
  readonly key: string;
  readonly icon: AppSymbolName;
  readonly number?: string;
  /** The full name, number included: the row's accessible label. */
  readonly label: string;
  /** The name without the number the card's badge already draws. */
  readonly text: string;
  /** A display choice: marked checked, and it may be the remembered pick. */
  readonly display: boolean;
  readonly selected: boolean;
  readonly lastUsed: boolean;
  readonly disabled: boolean;
  readonly onPress?: () => void;
};

type DisplayLayoutModel = {
  readonly icon: AppSymbolName;
  readonly text: string;
  readonly detail: string;
  readonly disabled: boolean;
  readonly onPress: () => void;
};

/**
 * The rows both surfaces draw, resolved once: numbering duplicate display
 * names, the remembered display as a preselection, the layout action and the
 * notes. Nothing here shares by itself.
 */
function useDisplayModel(props: MirrorDisplayPopoverProps) {
  const gt = useGT();
  const changingLayout = useRef(false);
  const [changing, setChanging] = useState(false);
  const screen = props.sources.screen;
  const screensOnly = props.picker === "screens";
  /** Preselection only: the remembered pick never shares on its own. */
  const effectiveCurrentDisplayId = props.currentDisplayId ?? props.rememberedDisplayId;
  const layoutDetail = props.onlyDisplay
    ? gt`Return windows to their original displays.`
    : gt`Move Mac windows here until you disconnect or use your Mac.`;
  const displayNames = new Set(screen.displays.map((display) => display.name));
  const showDefaultScreenAction =
    screen.displays.length === 0 && screen.currentDisplayId === undefined;
  const rows: DisplayRowModel[] = [];
  if (screensOnly && screen.offered) {
    if (showDefaultScreenAction) {
      rows.push({
        key: "start-screen",
        icon: "play.fill",
        label: gt`Start screen mirror`,
        text: gt`Start screen mirror`,
        display: false,
        selected: false,
        lastUsed: false,
        disabled: props.disabled,
        onPress: () => props.onShareScreen(),
      });
    }
    for (const display of screen.displays) {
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
      const matched = display.id === MATCHED_DISPLAY_ID;
      const number = matched
        ? undefined
        : (/\((\d{1,2})\)$/.exec(label)?.[1] ?? /^(\d{1,2})\. /.exec(label)?.[1]);
      rows.push({
        key: display.id,
        icon: matched ? "iphone" : "desktopcomputer",
        number,
        label,
        text: number ? label.replace(/ \(\d{1,2}\)$/, "").replace(/^\d{1,2}\. /, "") : label,
        display: true,
        selected,
        lastUsed: selected && props.currentDisplayId === undefined,
        disabled: props.disabled || changing,
        onPress: () => props.onShareScreen(display.id, label),
      });
    }
  }
  const layout: DisplayLayoutModel | null =
    props.currentDisplayId === MATCHED_DISPLAY_ID &&
    props.onlyDisplay !== undefined &&
    props.onOnlyDisplay
      ? {
          icon: props.onlyDisplay ? "arrow.uturn.backward" : "macwindow",
          text: props.onlyDisplay ? gt`Restore Mac windows` : gt`Use only this display`,
          detail: layoutDetail,
          disabled: props.disabled || changing,
          onPress: () => {
            if (changingLayout.current || !props.onOnlyDisplay) return;
            changingLayout.current = true;
            setChanging(true);
            void props.onOnlyDisplay(!props.onlyDisplay).finally(() => {
              changingLayout.current = false;
              setChanging(false);
            });
          },
        }
      : null;
  return {
    gt,
    screensOnly,
    rows,
    layout,
    ruleNote:
      screen.displays.length > 0
        ? gt`One display at a time. Choosing another replaces the current share.`
        : null,
    // The unavailable line replaces the action notice, never repeats it.
    displayNotice: props.unavailableNotice ? null : props.displayNotice,
    hasWindows: props.onRequestWindow !== null || props.currentWindowLabel !== null,
  };
}

/** The in-window card iOS keeps: one anchored surface under the Display chip. */
function MirrorDisplayCard(props: MirrorDisplayPopoverProps) {
  const model = useDisplayModel(props);
  const gt = model.gt;
  return (
    <OverlayPortal>
      <GlassSurface
        opaque
        role="menu"
        accessibilityLabel={model.screensOnly ? gt`Display options` : gt`Window`}
        onAccessibilityEscape={props.onClose}
        style={[
          {
            borderRadius: 20,
            overflow: "hidden",
            backgroundColor: "#1C1D20",
            borderColor: "rgba(255,255,255,0.08)",
            borderWidth: 1,
            elevation: 6,
          },
          props.cardStyle,
        ]}
      >
        <ScrollView
          bounces={false}
          keyboardShouldPersistTaps="handled"
          style={{ flexShrink: 1 }}
          contentContainerStyle={{ paddingVertical: 4 }}
        >
          <DisplayNotices notice={model.displayNotice} screensOnly={model.screensOnly} onDark />
          {props.unavailableNotice ? (
            <AppText className="px-3 py-2 text-sm text-white/75">{props.unavailableNotice}</AppText>
          ) : model.screensOnly ? (
            model.rows.length > 0 ? (
              <>
                {model.ruleNote ? (
                  <AppText className="px-3 py-1 text-xs text-white/60">{model.ruleNote}</AppText>
                ) : null}
                {model.rows.map((row) => (
                  <PickerRow
                    key={row.key}
                    icon={row.icon}
                    wrapTitle={row.display}
                    displayNumber={row.number}
                    text={row.text}
                    label={
                      row.display ? `${row.label}${row.selected ? ", selected" : ""}` : row.label
                    }
                    selected={row.display ? row.selected : undefined}
                    detail={row.lastUsed ? gt`Last used` : undefined}
                    disabled={row.disabled}
                    onPress={row.onPress}
                  />
                ))}
                {model.layout ? (
                  <View className="mt-1 border-t border-white/10 pt-1">
                    <PickerRow
                      icon={model.layout.icon}
                      wrapTitle
                      text={model.layout.text}
                      detail={model.layout.detail}
                      hint={model.layout.detail}
                      disabled={model.layout.disabled}
                      onPress={model.layout.onPress}
                    />
                  </View>
                ) : null}
              </>
            ) : (
              <AppText className="px-3 py-2 text-sm text-white/75">
                {gt`No screens are offered right now.`}
              </AppText>
            )
          ) : model.hasWindows ? (
            <>
              {props.onRequestWindow ? (
                <PickerRow
                  icon="macwindow"
                  text={gt`Choose a window`}
                  disabled={props.disabled}
                  onPress={props.onRequestWindow}
                />
              ) : null}
              {props.currentWindowLabel ? (
                <PickerRow
                  icon="macwindow"
                  text={props.currentWindowLabel}
                  detail={gt`Showing`}
                  label={`${props.currentWindowLabel}, ${gt`Showing`}`}
                />
              ) : null}
            </>
          ) : (
            <AppText className="px-3 py-2 text-sm text-white/75">
              {gt`No windows are available.`}
            </AppText>
          )}
        </ScrollView>
      </GlassSurface>
    </OverlayPortal>
  );
}

/**
 * Android's native sheet: the screen list as grouped Material rows with the
 * platform's own ripple, radio state, TalkBack order and dismissal. It is not
 * anchored to the bar, so a fold, split or book posture change cannot detach
 * it; Back, a swipe or a tap outside close it without an action.
 */
function MirrorDisplaySheet(props: MirrorDisplayPopoverProps) {
  const model = useDisplayModel(props);
  const gt = model.gt;
  const insets = useSafeAreaInsets();
  const [closing, setClosing] = useState(false);
  const title = model.screensOnly ? gt`Display options` : gt`Window`;
  const actionRows = model.rows.filter((row) => !row.display);
  const choiceRows = model.rows.filter((row) => row.display);
  return (
    <Sheet
      title={title}
      closing={closing}
      onClose={props.onClose}
      onAndroidCloseRequest={() => setClosing(true)}
    >
      <ScrollView
        className="flex-1 bg-sheet-solid"
        contentContainerClassName="gap-3 p-4"
        contentContainerStyle={{ paddingBottom: insets.bottom + 16 }}
      >
        <DisplayNotices notice={model.displayNotice} screensOnly={model.screensOnly} />
        {props.unavailableNotice ? (
          <AppText className="text-sm text-foreground-muted">{props.unavailableNotice}</AppText>
        ) : model.screensOnly ? (
          model.rows.length > 0 ? (
            <ListSection footer={model.ruleNote ?? undefined}>
              {actionRows.map((row) => (
                <DisplayAction key={row.key} row={row} />
              ))}
              <View accessibilityRole="radiogroup" accessibilityLabel={gt`Displays`}>
                {choiceRows.map((row, index) => (
                  <ListChoiceRow
                    key={row.key}
                    label={row.label}
                    description={row.lastUsed ? gt`Last used` : undefined}
                    leading={
                      <SymbolView
                        name={row.icon}
                        size={22}
                        tintColorClassName="accent-icon"
                        type="monochrome"
                      />
                    }
                    selected={row.selected}
                    // The start action above is a row too: separate from it.
                    separated={index > 0 || actionRows.length > 0}
                    disabled={row.disabled}
                    onPress={() => row.onPress?.()}
                  />
                ))}
              </View>
              {model.layout ? (
                <View className="border-t border-border-subtle">
                  <LayoutAction action={model.layout} />
                </View>
              ) : null}
            </ListSection>
          ) : (
            <AppText className="text-sm text-foreground-muted">
              {gt`No screens are offered right now.`}
            </AppText>
          )
        ) : model.hasWindows ? (
          <ListSection>
            {props.onRequestWindow ? (
              <RowPressable
                accessibilityRole="button"
                accessibilityLabel={gt`Choose a window`}
                accessibilityState={{ disabled: props.disabled }}
                disabled={props.disabled}
                onPress={props.onRequestWindow}
              >
                <ListRowLayout icon="macwindow" label={gt`Choose a window`} />
              </RowPressable>
            ) : null}
            {props.currentWindowLabel ? (
              <View
                accessible
                accessibilityRole="text"
                accessibilityLabel={`${props.currentWindowLabel}, ${gt`Showing`}`}
              >
                <ListRowLayout
                  icon="macwindow"
                  label={props.currentWindowLabel}
                  description={gt`Showing`}
                />
              </View>
            ) : null}
          </ListSection>
        ) : (
          <AppText className="text-sm text-foreground-muted">
            {gt`No windows are available.`}
          </AppText>
        )}
      </ScrollView>
    </Sheet>
  );
}

/** A one-shot action row: start the mirror, or open the window chooser. */
function DisplayAction(props: { readonly row: DisplayRowModel }) {
  const { row } = props;
  return (
    <RowPressable
      accessibilityRole="button"
      accessibilityLabel={row.text}
      accessibilityState={{ disabled: row.disabled }}
      disabled={row.disabled}
      onPress={() => row.onPress?.()}
    >
      <ListRowLayout icon={row.icon} label={row.text} />
    </RowPressable>
  );
}

/** The layout toggle as a plain Material row: it acts in place, so no chevron. */
function LayoutAction(props: { readonly action: DisplayLayoutModel }) {
  const { action } = props;
  return (
    <RowPressable
      accessibilityRole="button"
      accessibilityLabel={action.text}
      accessibilityHint={action.detail}
      accessibilityState={{ disabled: action.disabled }}
      disabled={action.disabled}
      onPress={action.onPress}
    >
      <ListRowLayout
        icon={action.icon}
        label={action.text}
        description={action.detail}
        disabled={action.disabled}
      />
    </RowPressable>
  );
}

/** The action notice the Display surface owns, above the list. */
function DisplayNotices(props: {
  readonly notice?: string | null;
  readonly screensOnly: boolean;
  /** The iOS card is always dark; the Android sheet follows the theme. */
  readonly onDark?: boolean;
}) {
  if (!props.screensOnly || !props.notice) return null;
  return (
    <AppText
      accessibilityRole="alert"
      className={props.onDark ? "px-3 py-2 text-sm text-white" : "text-sm text-foreground"}
    >
      {props.notice}
    </AppText>
  );
}

/**
 * One compact dropdown row: a leading icon, a title (plus an optional muted
 * detail), and a trailing checkmark for the active choice. Without a press it
 * is plain text, so a status can never read as an action.
 */
function PickerRow(props: {
  readonly icon: AppSymbolName;
  readonly displayNumber?: string | undefined;
  readonly wrapTitle?: boolean;
  readonly text: string;
  readonly detail?: string;
  readonly label?: string;
  readonly selected?: boolean;
  readonly disabled?: boolean;
  readonly hint?: string;
  readonly onPress?: () => void;
  readonly ref?: Ref<ElementRef<typeof Pressable>>;
}) {
  const className = [
    "min-h-[44px] android:min-h-[48px] flex-row items-center gap-3 px-3 py-2",
    props.disabled ? "opacity-[0.38]" : props.onPress ? "active:bg-white/10" : "",
    props.selected ? "bg-white/5" : "",
  ].join(" ");
  const body = (
    <>
      {props.displayNumber ? (
        <View accessible={false} className="w-6 items-center">
          <View className="h-[17px] w-6 items-center justify-center rounded-[4px] border-[1.5px] border-white/75">
            <AppText
              allowFontScaling={false}
              className="text-[11px] leading-[13px] font-t3-medium text-white"
            >
              {props.displayNumber}
            </AppText>
          </View>
          <View className="h-[2px] w-[3px] bg-white/75" />
          <View className="h-[1.5px] w-3 rounded-full bg-white/75" />
        </View>
      ) : (
        <View className="w-6 items-center">
          <SymbolView name={props.icon} size={18} tintColorClassName="accent-white/75" />
        </View>
      )}
      <View className="min-w-0 flex-1">
        <AppText
          numberOfLines={props.wrapTitle ? undefined : props.icon === "macwindow" ? 2 : 1}
          ellipsizeMode="middle"
          className="text-[15px] font-t3-medium text-white"
        >
          {props.text}
        </AppText>
        {props.detail ? <AppText className="text-xs text-white/75">{props.detail}</AppText> : null}
      </View>
      {props.selected !== undefined ? (
        <View className="w-4 shrink-0 items-center">
          {props.selected ? (
            <SymbolView name="checkmark" size={16} tintColorClassName="accent-white" />
          ) : null}
        </View>
      ) : null}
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
      ref={props.ref}
      accessibilityRole="button"
      accessibilityLabel={props.label ?? props.text}
      accessibilityValue={props.selected && props.detail ? { text: props.detail } : undefined}
      accessibilityHint={props.hint}
      accessibilityState={{ selected: props.selected, disabled: props.disabled }}
      disabled={props.disabled}
      onPress={props.onPress}
      className={className}
    >
      {body}
    </Pressable>
  );
}
