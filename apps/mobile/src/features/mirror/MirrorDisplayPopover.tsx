/**
 * The Display picker: a compact anchored dropdown from the Display chip in
 * the top bar (or beside the Duo rail), per the Neon rail spec §4 row 1.
 *
 * It lists only the two choices it owns: Screens (each Mac display with a
 * checkmark on the active one, or the default start action) and Windows when
 * the Mac offers them (the active window, inline choices, and the chooser).
 * Quality, Keys, Spaces and the split setting live in the overflow menu, so
 * this surface never grows an orphan section. The card keeps window focus (no
 * RN Modal), so the keyboard stays up while choosing.
 *
 * Round 2 kept the picker honest about ownership: chooser rows each carry
 * their own offer (choice ids are offer-scoped), rows act only on `ready`
 * offers, and the card answers the assistive escape gesture.
 *
 * Round 4 lists a ready window offer's choices right in the card (no extra
 * chooser step while the Mac's offer is already shareable), validated again
 * at pick time against the live offer, the opening and the window epoch. A
 * superseded offer refuses with an honest notice, and the window states are
 * named (loading, empty, refused, failed with a Retry for that page) instead of
 * an empty list. Displays preselect the Mac's remembered pick without ever
 * sharing it automatically.
 */

import { useGT } from "gt-react-native";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ElementRef,
  type Ref,
} from "react";
import {
  AccessibilityInfo,
  ActivityIndicator,
  findNodeHandle,
  Platform,
  Pressable,
  ScrollView,
  View,
  type ViewStyle,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { MOBILE_SHAPE } from "../../lib/designTokens";
import { AppText } from "../../components/ui/AppText";
import { SymbolView, type AppSymbolName } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { OverlayPortal } from "../../components/ui/OverlayPortal";
import { RowPressable } from "../../components/ui/RowPressable";
import { Sheet } from "../../components/ui/Sheet";
import type {
  Sources,
  WindowChoice,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import {
  flattenOfferPages,
  isOfferActionable,
  isWindowListTerminal,
  windowListCopy,
  windowListState,
  type WindowOfferPage,
} from "./mirrorOffers.ts";
import { canRestoreChooserFocus } from "./popoverDismiss.ts";

const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

/**
 * Spoken name for one window choice. The visible row already shows the
 * choice's detail ("Minimized", …), so the accessibility label must carry a
 * nonempty detail too — otherwise two choices sharing an app and title
 * sound identical.
 */
function windowChoiceLabel(choice: Pick<WindowChoice, "app" | "title" | "detail">): string {
  const detail = choice.detail?.trim() ? `, ${choice.detail.trim()}` : "";
  return `Share ${choice.app}, ${choice.title}${detail}`;
}

function windowChoicePendingLabel(choice: Pick<WindowChoice, "app" | "title" | "detail">): string {
  const detail = choice.detail?.trim() ? `, ${choice.detail.trim()}` : "";
  return `${choice.app}, ${choice.title}${detail} (not ready)`;
}

export function MirrorDisplayPopover(props: {
  readonly cardStyle: ViewStyle;
  readonly sources: Sources;
  readonly windowEpoch: number;
  readonly getWindowEpoch: () => number;
  readonly currentDisplayId?: string;
  /**
   * The last display this Mac shared, for preselection only. The card marks
   * the remembered row active when nothing is shared yet; opening the card
   * never shares it automatically.
   */
  readonly rememberedDisplayId?: string;
  readonly currentWindowLabel: string | null;
  readonly unavailableNotice: string | null;
  /** While an action is in flight the rows refuse new taps (no stacking). */
  readonly disabled: boolean;
  /**
   * The live window offer from the session. Rows whose offerId matches are
   * re-gated to its phase, and a new offerId refetches page 0 — a page that
   * arrived `pending` must not stay disabled after the Mac makes it `ready`,
   * and a superseded `ready` row must not stay tappable.
   */
  readonly liveOffer?: WindowOffer;
  readonly onShareScreen: (displayId?: string, label?: string) => void;
  readonly onRequestWindow: (() => void) | null;
  readonly onShareWindowId: (windowId: number) => void;
  readonly onShareWindowChoice: (opts: { offerId: string; choiceId: string }) => void;
  /**
   * One page of the Mac's window catalog. A rejected request is a failure,
   * never an empty offer: the chooser names it and offers Retry for that page.
   */
  readonly requestWindowChoices: (opts?: {
    catalog?: "running" | "installed";
    page?: number;
  }) => Promise<WindowOffer>;
  /**
   * Whether this render's opening is still live: same record, route front,
   * same owner and generation. Checked again at every delayed chooser focus
   * delivery, so a blur/refocus, an owner change or a reopen cannot revive it.
   */
  readonly isOpeningLive: () => boolean;
  readonly onClose: () => void;
}) {
  const gt = useGT();
  const requestWindowLabel = gt`Choose a window`;
  const startScreenMirrorLabel = gt`Start screen mirror`;
  const insets = useSafeAreaInsets();
  const windowOffered = props.sources.window.offered;
  const [chooserOpen, setChooserOpen] = useState(false);
  /** Focus returns here, not to the stage, when the chooser closes. */
  const shareWindowRowRef = useRef<ElementRef<typeof Pressable>>(null);
  const scrollRef = useRef<ElementRef<typeof ScrollView>>(null);
  /** Chooser instance: a late callback from an older sheet is ignored. */
  const chooserIdRef = useRef(0);
  const chooserEpochRef = useRef(props.windowEpoch);
  const committedEpochRef = useRef(props.windowEpoch);
  const chooserPickedRef = useRef(false);
  const chooserHandledRef = useRef<number | null>(null);
  const mountedRef = useRef(true);
  /** The one queued chooser focus restore; cancelled when this card goes. */
  const focusFrameRef = useRef<number | null>(null);
  /** The newest live offer; a pick validates against this, not its render. */
  const liveOfferRef = useRef(props.liveOffer);
  useEffect(() => {
    liveOfferRef.current = props.liveOffer;
  });
  /** A refused stale pick explains itself until the next offer arrives. */
  const [windowNotice, setWindowNotice] = useState<string | null>(null);
  const liveOfferId = props.liveOffer?.offerId;
  // The notice belongs to the superseded offer; a new one clears it.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a new offer retires the stale-pick notice
  useEffect(() => {
    setWindowNotice(null);
  }, [liveOfferId]);
  useLayoutEffect(() => {
    // Setup restores the flag: an effect replay (cleanup then setup) must not
    // leave a mounted popover looking unmounted.
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
      if (focusFrameRef.current !== null) cancelAnimationFrame(focusFrameRef.current);
      focusFrameRef.current = null;
    };
  }, []);

  // Retire even a closed chooser whose native dismissal still has focus work queued.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- retire the native chooser during the capability-loss commit
  useLayoutEffect(() => {
    if (windowOffered && committedEpochRef.current === props.windowEpoch) return;
    committedEpochRef.current = props.windowEpoch;
    chooserIdRef.current += 1;
    setChooserOpen(false);
  }, [windowOffered, props.windowEpoch]);

  const chooserId = chooserIdRef.current;
  const isChooserLive = () =>
    mountedRef.current &&
    chooserIdRef.current === chooserId &&
    chooserEpochRef.current === props.getWindowEpoch() &&
    chooserHandledRef.current !== chooserId &&
    props.isOpeningLive();

  const openChooser = () => {
    if (chooserOpen || props.windowEpoch !== props.getWindowEpoch() || !props.isOpeningLive())
      return;
    chooserEpochRef.current = props.windowEpoch;
    chooserIdRef.current += 1;
    chooserPickedRef.current = false;
    chooserHandledRef.current = null;
    setChooserOpen(true);
  };

  /**
   * Ordinary dismissal of the chooser. The native sheet's onDismiss and
   * onNativeDismiss can both arrive, and a row pick unmounts it too, so the
   * restore is consumed once per chooser instance, only on the current
   * chooser, and only after the row is proven visible with a positive area in
   * the scroll viewport. The instance id arrives from the sheet's own render:
   * a late callback from an older sheet can never close or focus the
   * reopened one. The row node captured for measurement is the same node
   * resolved for focus.
   */
  const dismissChooser = useCallback(
    (chooser: number) => {
      if (chooserIdRef.current !== chooser) return;
      // A dead opening may still close its own sheet, but schedules no focus.
      const openingLive = () =>
        chooserEpochRef.current === props.getWindowEpoch() && props.isOpeningLive();
      const canMeasure = () =>
        mountedRef.current &&
        chooserIdRef.current === chooser &&
        !chooserPickedRef.current &&
        openingLive();
      setChooserOpen(false);
      if (chooserHandledRef.current === chooser) return;
      chooserHandledRef.current = chooser;
      if (!openingLive()) return;
      // A dismissal can replace a still-pending one: cancel first, or the
      // older callback survives and clears the newer id when it fires.
      if (focusFrameRef.current !== null) cancelAnimationFrame(focusFrameRef.current);
      focusFrameRef.current = requestAnimationFrame(() => {
        focusFrameRef.current = null;
        if (!canMeasure()) return;
        const row = shareWindowRowRef.current;
        const scroll = scrollRef.current?.getNativeScrollRef() ?? null;
        if (row === null || scroll === null) return;
        row.measureInWindow((rowX, rowY, rowW, rowH) => {
          if (!canMeasure()) return;
          scroll.measureInWindow((scrollX, scrollY, scrollW, scrollH) => {
            if (!canMeasure()) return;
            // A zero-width, zero-height or disjoint rectangle is not visible.
            const rowVisible =
              rowW > 0 &&
              rowH > 0 &&
              scrollW > 0 &&
              scrollH > 0 &&
              Math.min(rowY + rowH, scrollY + scrollH) > Math.max(rowY, scrollY) &&
              Math.min(rowX + rowW, scrollX + scrollW) > Math.max(rowX, scrollX);
            let rowTag: number | null = null;
            try {
              rowTag = findNodeHandle(row) ?? null;
            } catch {
              rowTag = null;
            }
            if (
              rowTag === null ||
              !canRestoreChooserFocus({
                requestedChooser: chooser,
                currentChooser: chooserIdRef.current,
                mounted: mountedRef.current,
                picked: chooserPickedRef.current,
                openingLive: openingLive(),
                rowVisible,
                rowTag,
              })
            ) {
              return;
            }
            try {
              AccessibilityInfo.setAccessibilityFocus(rowTag);
            } catch {
              // Best effort: the sheet still closes.
            }
          });
        });
      });
    },
    [props.isOpeningLive, props.getWindowEpoch],
  );

  // The chooser is a native sheet in its own dialog window: Android Back is
  // dispatched to that dialog first and dismisses it natively, which reports
  // onDismiss/onNativeDismiss back to dismissChooser. A JS Back listener here
  // would be inert while the sheet is focused and could only race the native
  // dismissal, so the sheet's own close stays the one path.

  const screen = props.sources.screen;
  /** Preselection only: the remembered pick never shares on its own. */
  const effectiveCurrentDisplayId = props.currentDisplayId ?? props.rememberedDisplayId;
  /**
   * A ready offer lists its choices right in the card: no extra
   * "Share a window" step while the Mac's offer is already shareable. Both
   * native publishers send offered:false beside a ready window.offer, so
   * the list keys off the live offer itself, never the legacy flag.
   */
  const liveWindowOffer = props.liveOffer;
  const showWindowSection =
    windowOffered || props.currentWindowLabel !== null || liveWindowOffer !== undefined;
  const inlineOffer =
    liveWindowOffer !== undefined &&
    liveWindowOffer.phase === "ready" &&
    liveWindowOffer.choices.length > 0
      ? liveWindowOffer
      : null;
  /**
   * Pick-time validation mirrors the chooser: the row acts only while its
   * offer is still the live one, the opening still owns the route and the
   * window catalog has not been revoked. A superseded offer refuses with an
   * honest notice instead of sharing a stale window.
   */
  const pickInlineChoice = (offerId: string, choiceId: string) => {
    const live = liveOfferRef.current;
    if (
      live === undefined ||
      live.offerId !== offerId ||
      live.phase !== "ready" ||
      props.windowEpoch !== props.getWindowEpoch() ||
      !props.isOpeningLive()
    ) {
      setWindowNotice(gt`The window list changed. Pick again.`);
      return;
    }
    props.onShareWindowChoice({ offerId, choiceId });
  };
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
  const windowRows = [
    ...(props.onRequestWindow
      ? [
          <PickerRow
            key="request-window"
            icon="macwindow"
            text={requestWindowLabel}
            disabled={props.disabled}
            onPress={props.onRequestWindow}
          />,
        ]
      : []),
    ...(showWindowSection
      ? [
          ...(props.currentWindowLabel
            ? [
                <PickerRow
                  key="current-window"
                  icon="macwindow"
                  text={props.currentWindowLabel}
                  label={props.currentWindowLabel}
                />,
              ]
            : []),
          ...(windowOffered || liveWindowOffer !== undefined
            ? [
                ...(windowNotice
                  ? [
                      <AppText
                        key="window-notice"
                        className="px-3 py-1 text-xs text-foreground-muted"
                      >
                        {windowNotice}
                      </AppText>,
                    ]
                  : []),
                ...props.sources.siblings.map((sibling) => (
                  <PickerRow
                    key={`sibling-${sibling.windowId}`}
                    icon="macwindow"
                    text={`${sibling.app} — ${sibling.title}`}
                    label={`Share ${sibling.app}, ${sibling.title}`}
                    disabled={props.disabled}
                    onPress={() => props.onShareWindowId(sibling.windowId)}
                  />
                )),
                ...(inlineOffer !== null
                  ? inlineOffer.choices.map((choice) => (
                      <PickerRow
                        key={`${inlineOffer.offerId}:${choice.id}`}
                        icon="macwindow"
                        text={choice.title}
                        detail={[choice.app, choice.detail].filter(Boolean).join(" · ")}
                        label={windowChoiceLabel(choice)}
                        disabled={props.disabled}
                        onPress={() => pickInlineChoice(inlineOffer.offerId, choice.id)}
                      />
                    ))
                  : [
                      ...(liveWindowOffer === undefined ||
                      liveWindowOffer.phase === "pending" ||
                      liveWindowOffer.phase === "available"
                        ? [
                            <View
                              key="window-loading"
                              className="flex-row items-center gap-2 px-3 py-2"
                            >
                              <ActivityIndicator accessibilityLabel="Loading windows" />
                              <AppText className="text-sm text-foreground-muted">
                                {gt`Loading windows…`}
                              </AppText>
                            </View>,
                          ]
                        : liveWindowOffer.phase === "denied"
                          ? [
                              <AppText
                                key="window-denied"
                                className="px-3 py-2 text-sm text-foreground-muted"
                              >
                                {gt`The Mac did not allow window sharing.`}
                              </AppText>,
                            ]
                          : [
                              <AppText
                                key="window-empty"
                                className="px-3 py-2 text-sm text-foreground-muted"
                              >
                                {gt`No windows are available.`}
                              </AppText>,
                            ]),
                      <PickerRow
                        key="open-chooser"
                        ref={shareWindowRowRef}
                        icon="macwindow"
                        text={gt`Share a window…`}
                        label="Share a window"
                        hint="Opens the window chooser"
                        disabled={props.disabled}
                        onPress={openChooser}
                      />,
                    ]),
              ]
            : []),
        ]
      : []),
  ];
  const hasSections = screenRows.length > 0 || windowRows.length > 0;
  const sectionLabel = (text: string) => (
    <AppText
      accessibilityRole="header"
      className="px-3 pb-1 pt-2 text-xs font-t3-bold uppercase text-foreground-muted"
    >
      {text}
    </AppText>
  );

  return (
    <OverlayPortal>
      <GlassSurface
        glassEffectStyle="regular"
        role="menu"
        accessibilityLabel="Display options"
        onAccessibilityEscape={props.onClose}
        style={[
          {
            borderRadius:
              Platform.OS === "android" ? MOBILE_SHAPE.group.android : MOBILE_SHAPE.group.ios,
            overflow: "hidden",
          },
          props.cardStyle,
        ]}
      >
        <View className="gap-2 pl-5 pr-2 pt-2">
          <View className="flex-row items-center justify-between gap-3">
            <AppText accessibilityRole="header" className="text-base font-t3-bold text-foreground">
              Display
            </AppText>
            {/* Dismissal is not cancellation: this stays enabled while a share
                action is in flight, exactly like the scrim behind it. */}
            <Pressable
              accessibilityRole="button"
              accessibilityLabel="Close display options"
              onPress={props.onClose}
              className={`items-center justify-center rounded-full ${HIT_TARGET}`}
            >
              <SymbolView name="xmark" size={18} tintColorClassName="accent-foreground" />
            </Pressable>
          </View>
        </View>
        <ScrollView
          ref={scrollRef}
          showsVerticalScrollIndicator
          contentContainerStyle={{
            paddingVertical: 4,
            paddingBottom: Math.max(insets.bottom, 6),
          }}
        >
          {props.unavailableNotice ? (
            <AppText className="px-3 py-2 text-sm text-foreground-muted">
              {props.unavailableNotice}
            </AppText>
          ) : hasSections ? (
            <View>
              {screenRows.length > 0 ? (
                <View>
                  {sectionLabel(gt`Screens`)}
                  {screenRows}
                </View>
              ) : null}

              {props.onRequestWindow ? (
                <RowPressable
                  accessibilityRole="button"
                  accessibilityLabel={requestWindowLabel}
                  disabled={props.disabled}
                  onPress={props.onRequestWindow}
                  className="min-h-[48px] items-center justify-center rounded-2xl border border-border px-4 py-3"
                >
                  <AppText className="text-center text-base font-t3-medium text-foreground">
                    {requestWindowLabel}
                  </AppText>
                </RowPressable>
              ) : null}

              {showWindowSection ? (
                <View className="gap-2">
                  <AppText className="px-2 text-xs font-t3-bold uppercase text-foreground-muted">
                    {gt`Window`}
                  </AppText>
                  {props.currentWindowLabel ? (
                    <View className="rounded-2xl bg-secondary px-4 py-3">
                      <AppText
                        numberOfLines={1}
                        className="text-base font-t3-medium text-secondary-foreground"
                      >
                        {props.currentWindowLabel}
                      </AppText>
                    </View>
                  ) : null}
                </View>
              ) : null}
              {windowOffered || liveWindowOffer !== undefined ? (
                <View className="gap-2">
                  {windowNotice ? (
                    <AppText className="px-2 py-1 text-xs text-foreground-muted">
                      {windowNotice}
                    </AppText>
                  ) : null}
                  {props.sources.siblings.map((sibling) => (
                    <RowPressable
                      key={sibling.windowId}
                      accessibilityRole="button"
                      accessibilityLabel={`Share ${sibling.app}, ${sibling.title}`}
                      disabled={props.disabled}
                      onPress={() => props.onShareWindowId(sibling.windowId)}
                      className="rounded-2xl bg-secondary px-4 py-3"
                    >
                      <AppText
                        numberOfLines={1}
                        className="text-base text-secondary-foreground"
                      >{`${sibling.app} — ${sibling.title}`}</AppText>
                    </RowPressable>
                  ))}
                  {inlineOffer !== null ? (
                    inlineOffer.choices.map((choice) => (
                      <RowPressable
                        key={`${inlineOffer.offerId}:${choice.id}`}
                        accessibilityRole="button"
                        accessibilityLabel={windowChoiceLabel(choice)}
                        disabled={props.disabled}
                        onPress={() => pickInlineChoice(inlineOffer.offerId, choice.id)}
                        className="rounded-2xl bg-secondary px-4 py-3"
                      >
                        <View className="gap-0.5">
                          <AppText className="text-base font-t3-medium text-secondary-foreground">
                            {choice.title}
                          </AppText>
                          <AppText className="text-xs text-foreground-muted">
                            {[choice.app, choice.detail].filter(Boolean).join(" · ")}
                          </AppText>
                        </View>
                      </RowPressable>
                    ))
                  ) : (
                    <>
                      {liveWindowOffer === undefined ||
                      liveWindowOffer.phase === "pending" ||
                      liveWindowOffer.phase === "available" ? (
                        <View className="flex-row items-center gap-2 px-2 py-3">
                          <ActivityIndicator accessibilityLabel="Loading windows" />
                          <AppText className="text-sm text-foreground-muted">
                            {gt`Loading windows…`}
                          </AppText>
                        </View>
                      ) : liveWindowOffer.phase === "denied" ? (
                        <AppText className="px-2 py-3 text-sm text-foreground-muted">
                          {gt`The Mac did not allow window sharing.`}
                        </AppText>
                      ) : (
                        <AppText className="px-2 py-3 text-sm text-foreground-muted">
                          {gt`No windows are available.`}
                        </AppText>
                      )}
                      <RowPressable
                        ref={shareWindowRowRef}
                        accessibilityRole="button"
                        accessibilityLabel="Share a window"
                        accessibilityHint="Opens the window chooser"
                        disabled={props.disabled}
                        onPress={openChooser}
                        className="items-center rounded-2xl border border-border px-4 py-3"
                      >
                        <AppText className="text-base font-t3-medium text-foreground">
                          Share a window…
                        </AppText>
                      </RowPressable>
                    </>
                  )}
                </View>
              ) : null}
            </View>
          ) : (
            <AppText className="px-3 py-2 text-sm text-foreground-muted">
              {gt`No screens or windows are offered right now.`}
            </AppText>
          )}
        </ScrollView>
      </GlassSurface>
      {windowOffered && chooserOpen ? (
        <WindowChooserSheet
          onClose={() => dismissChooser(chooserId)}
          isLive={isChooserLive}
          liveOffer={props.liveOffer}
          onPick={(offerId, choiceId) => {
            if (!isChooserLive()) return;
            chooserPickedRef.current = true;
            chooserHandledRef.current = chooserId;
            setChooserOpen(false);
            props.onShareWindowChoice({ offerId, choiceId });
          }}
          requestWindowChoices={props.requestWindowChoices}
        />
      ) : null}
    </OverlayPortal>
  );
}

/**
 * One compact dropdown row: a leading icon, one line (plus an optional muted
 * detail), and a trailing checkmark for the active choice. Without a press it
 * is plain text, so a status can never read as an action.
 */
function PickerRow(props: {
  readonly icon: AppSymbolName;
  readonly text: string;
  readonly detail?: string;
  readonly label?: string;
  readonly selected?: boolean;
  readonly checked?: boolean;
  readonly disabled?: boolean;
  readonly hint?: string;
  readonly onPress?: () => void;
  readonly ref?: Ref<ElementRef<typeof Pressable>>;
}) {
  const className = [
    "min-h-[44px] flex-row items-center gap-3 px-3 py-2",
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
      {props.checked ? (
        <SymbolView name="checkmark" size={16} tintColorClassName="accent-primary" />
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

function WindowChooserSheet(props: {
  readonly onClose: () => void;
  readonly isLive: () => boolean;
  readonly onPick: (offerId: string, choiceId: string) => void;
  readonly liveOffer?: WindowOffer;
  readonly requestWindowChoices: (opts?: {
    catalog?: "running" | "installed";
    page?: number;
  }) => Promise<WindowOffer>;
}) {
  const [pages, setPages] = useState<WindowOfferPage[]>([]);
  const [pageCount, setPageCount] = useState(0);
  const [loading, setLoading] = useState(true);
  /**
   * A failed page is kept apart from the offer list: it is not an empty or a
   * denied offer. Retry re-requests exactly this page, never automatically.
   */
  const [failedPage, setFailedPage] = useState<{ page: number; reset: boolean } | null>(null);
  const liveOfferId = props.liveOffer?.offerId;
  /**
   * The last live offer this sheet fetched under. It tells a list that closed
   * (live offer gone) from one that was never live, so the sheet can name the
   * close instead of keeping stale rows tappable.
   */
  const lastLiveOfferId = useRef<string | undefined>(undefined);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- remembers the live offer across its disappearance
  useEffect(() => {
    if (liveOfferId !== undefined) lastLiveOfferId.current = liveOfferId;
  }, [liveOfferId]);

  const fetchPage = (page: number, reset: boolean) => {
    if (!props.isLive()) return;
    setLoading(true);
    setFailedPage(null);
    void props.requestWindowChoices({ page }).then(
      (offer) => {
        if (!props.isLive()) return;
        const next: WindowOfferPage = {
          offerId: offer.offerId,
          phase: offer.phase,
          choices: offer.choices,
        };
        setPages((prev) => (reset ? [next] : [...prev, next]));
        setPageCount(offer.pageCount);
        setLoading(false);
      },
      () => {
        if (!props.isLive()) return;
        setLoading(false);
        setFailedPage({ page, reset });
      },
    );
  };

  // Initial open and every later offer: page 0 of the current offer.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- pager (re)loads page 0 on open and on offer change
  useEffect(() => {
    fetchPage(0, true);
  }, [liveOfferId]);

  const loadedPages = pages.length;
  const loadMore = () => {
    if (loading || failedPage !== null || loadedPages >= pageCount) return;
    fetchPage(loadedPages, false);
  };

  const rows = useMemo(() => {
    const live = props.liveOffer;
    return flattenOfferPages(
      live === undefined
        ? pages
        : pages.map((page) =>
            page.offerId === live.offerId ? { ...page, phase: live.phase } : page,
          ),
    );
  }, [pages, props.liveOffer]);
  const hasActionable = rows.some((row) => isOfferActionable(row.phase));
  /**
   * The newest page's state, with the live offer's phase applied to it. The
   * sheet keeps every fetched page, so one stale page is never the whole list.
   */
  const tail = pages.at(-1);
  const sheetState = windowListState(
    tail === undefined
      ? undefined
      : {
          phase:
            props.liveOffer !== undefined && tail.offerId === props.liveOffer.offerId
              ? props.liveOffer.phase
              : tail.phase,
          choices: tail.choices,
        },
    {
      failed: failedPage !== null,
      closed:
        pages.length > 0 && liveOfferId === undefined && lastLiveOfferId.current !== undefined,
    },
  );

  return (
    <Sheet title="Share a window" onClose={props.onClose}>
      <ScrollView contentContainerStyle={{ padding: 16, gap: 8 }}>
        {rows.map((row) => {
          const actionable = isOfferActionable(row.phase) && sheetState !== "closed";
          return (
            <RowPressable
              key={`${row.offerId}:${row.choice.id}`}
              accessibilityRole="button"
              accessibilityLabel={
                actionable ? windowChoiceLabel(row.choice) : windowChoicePendingLabel(row.choice)
              }
              accessibilityState={{ disabled: !actionable }}
              disabled={!actionable}
              onPress={() => props.onPick(row.offerId, row.choice.id)}
              className="rounded-2xl bg-secondary px-4 py-3"
            >
              <View className="gap-0.5">
                <AppText className="text-base font-t3-medium text-secondary-foreground">
                  {row.choice.title}
                </AppText>
                <AppText className="text-xs text-foreground-muted">
                  {[row.choice.app, row.choice.detail].filter(Boolean).join(" · ")}
                </AppText>
              </View>
            </RowPressable>
          );
        })}
        {failedPage !== null ? (
          <View className="gap-2 px-2 py-3">
            <AppText className="text-sm text-foreground-muted">
              Couldn’t load the window list.
            </AppText>
            <Pressable
              accessibilityRole="button"
              accessibilityLabel="Retry loading windows"
              onPress={() => fetchPage(failedPage.page, failedPage.reset)}
              className="items-center rounded-full bg-secondary px-4 py-3"
            >
              <AppText className="text-sm font-t3-medium text-secondary-foreground">Retry</AppText>
            </Pressable>
          </View>
        ) : sheetState === "pending" ? (
          rows.length === 0 ? (
            <View className="flex-row items-center gap-2 px-2 py-3">
              <ActivityIndicator accessibilityLabel="Loading windows" />
              <AppText className="text-sm text-foreground-muted">
                {windowListCopy.pending()}
              </AppText>
            </View>
          ) : !hasActionable ? (
            <AppText className="px-2 py-1 text-xs text-foreground-muted">
              The Mac has not made these windows ready to share yet.
            </AppText>
          ) : null
        ) : sheetState === "denied" ? (
          <AppText className="px-2 py-3 text-sm text-foreground-muted">
            {windowListCopy.denied()}
          </AppText>
        ) : sheetState === "closed" ? (
          <AppText className="px-2 py-3 text-sm text-foreground-muted">
            {windowListCopy.closed()}
          </AppText>
        ) : sheetState === "empty" && rows.length === 0 ? (
          <AppText className="px-2 py-3 text-sm text-foreground-muted">
            {windowListCopy.empty()}
          </AppText>
        ) : null}
        {failedPage === null && !isWindowListTerminal(sheetState) && loadedPages < pageCount ? (
          <Pressable
            accessibilityRole="button"
            accessibilityLabel="Load more windows"
            onPress={loadMore}
            className="items-center rounded-full bg-secondary px-4 py-3"
          >
            <AppText className="text-sm font-t3-medium text-secondary-foreground">
              Load more
            </AppText>
          </Pressable>
        ) : null}
      </ScrollView>
    </Sheet>
  );
}
