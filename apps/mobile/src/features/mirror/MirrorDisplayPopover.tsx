/**
 * Display and More → Window share the same anchored surface and opening
 * lifetime. Only Window can open a native chooser. The screen list keeps
 * keyboard focus and never shares the remembered display on open.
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
  Pressable,
  ScrollView,
  View,
  type ViewStyle,
} from "react-native";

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
  readonly onlyDisplay?: boolean | undefined;
  readonly onOnlyDisplay?: (enabled: boolean) => Promise<void>;
  readonly picker: "screens" | "windows";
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
  readonly displayNotice?: string | null;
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
  const screensOnly = props.picker === "screens";
  const lastUsed = gt`Last used`;
  /**
   * What the only-display row will do, shown under it and spoken as its hint.
   * One string feeds both, so the visible consequence and the announcement
   * cannot drift apart.
   */
  const onlyDisplayConsequence = props.onlyDisplay
    ? gt`Return windows to their original displays.`
    : gt`Move Mac windows here until you disconnect or use your Mac.`;
  const windowOffered = !screensOnly && props.sources.window.offered;
  const changingLayout = useRef(false);
  const [changing, setChanging] = useState(false);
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
  const matchedId = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231";
  const displayNames = new Set(screen.displays.map((display) => display.name));
  const showDefaultScreenAction =
    screen.displays.length === 0 && screen.currentDisplayId === undefined;
  const screenRows =
    screensOnly && screen.offered && (screen.displays.length > 0 || showDefaultScreenAction)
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
            const matched = display.id === matchedId;
            const number = matched
              ? undefined
              : (/\((\d{1,2})\)$/.exec(label)?.[1] ?? /^(\d{1,2})\. /.exec(label)?.[1]);
            return (
              <PickerRow
                key={display.id}
                icon={matched ? "iphone" : "desktopcomputer"}
                displayNumber={number}
                text={
                  number ? label.replace(/ \(\d{1,2}\)$/, "").replace(/^\d{1,2}\. /, "") : label
                }
                label={`${label}${selected ? ", selected" : ""}`}
                selected={selected}
                detail={selected && props.currentDisplayId === undefined ? lastUsed : undefined}
                disabled={props.disabled || changing}
                onPress={() => props.onShareScreen(display.id, label)}
              />
            );
          }),
        ]
      : [];
  const hasWindowList = windowOffered || liveWindowOffer !== undefined;
  const hasWindows =
    props.onRequestWindow !== null || props.currentWindowLabel !== null || hasWindowList;

  return (
    <OverlayPortal>
      <GlassSurface
        opaque
        role="menu"
        accessibilityLabel={screensOnly ? gt`Display options` : gt`Window`}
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
          ref={scrollRef}
          bounces={false}
          keyboardShouldPersistTaps="handled"
          style={{ flexShrink: 1 }}
          contentContainerStyle={{ paddingVertical: 4 }}
        >
          {screensOnly && props.displayNotice && !props.unavailableNotice ? (
            <AppText accessibilityRole="alert" className="px-3 py-2 text-sm text-white">
              {props.displayNotice}
            </AppText>
          ) : null}
          {props.unavailableNotice ? (
            <AppText className="px-3 py-2 text-sm text-white/75">{props.unavailableNotice}</AppText>
          ) : screensOnly ? (
            screenRows.length > 0 ? (
              <>
                {screenRows}
                {props.currentDisplayId === matchedId &&
                props.onlyDisplay !== undefined &&
                props.onOnlyDisplay ? (
                  <View className="mt-1 border-t border-white/10 pt-1">
                    <PickerRow
                      icon={props.onlyDisplay ? "arrow.uturn.backward" : "macwindow"}
                      text={props.onlyDisplay ? gt`Restore Mac windows` : gt`Use only this display`}
                      detail={onlyDisplayConsequence}
                      // The consequence is the action's result, so it is a
                      // hint: spoken before activation, never part of the
                      // name or a second state announcement.
                      hint={onlyDisplayConsequence}
                      disabled={props.disabled || changing}
                      onPress={() => {
                        if (changingLayout.current || !props.onOnlyDisplay) return;
                        changingLayout.current = true;
                        setChanging(true);
                        void props.onOnlyDisplay(!props.onlyDisplay).finally(() => {
                          changingLayout.current = false;
                          setChanging(false);
                        });
                      }}
                    />
                  </View>
                ) : null}
              </>
            ) : (
              <AppText className="px-3 py-2 text-sm text-white/75">
                {gt`No screens are offered right now.`}
              </AppText>
            )
          ) : hasWindows ? (
            <>
              {props.onRequestWindow ? (
                <PickerRow
                  icon="macwindow"
                  text={requestWindowLabel}
                  disabled={props.disabled}
                  onPress={props.onRequestWindow}
                />
              ) : null}
              {props.currentWindowLabel ? (
                <PickerRow icon="macwindow" text={props.currentWindowLabel} />
              ) : null}
              {hasWindowList ? (
                <>
                  {windowNotice ? (
                    <AppText className="px-3 py-1 text-xs text-white/75">{windowNotice}</AppText>
                  ) : null}
                  {props.sources.siblings.map((sibling) => (
                    <PickerRow
                      key={sibling.windowId}
                      icon="macwindow"
                      text={`${sibling.app} — ${sibling.title}`}
                      label={`Share ${sibling.app}, ${sibling.title}`}
                      disabled={props.disabled}
                      onPress={() => props.onShareWindowId(sibling.windowId)}
                    />
                  ))}
                  {inlineOffer !== null ? (
                    inlineOffer.choices.map((choice) => (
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
                  ) : (
                    <>
                      {liveWindowOffer === undefined ||
                      liveWindowOffer.phase === "pending" ||
                      liveWindowOffer.phase === "available" ? (
                        <View className="flex-row items-center gap-2 px-3 py-2">
                          <ActivityIndicator accessibilityLabel="Loading windows" />
                          <AppText className="shrink text-sm text-white/75">
                            {gt`Loading windows…`}
                          </AppText>
                        </View>
                      ) : (
                        <AppText className="px-3 py-2 text-sm text-white/75">
                          {liveWindowOffer.phase === "denied"
                            ? gt`The Mac did not allow window sharing.`
                            : gt`No windows are available.`}
                        </AppText>
                      )}
                      {windowOffered ? (
                        <PickerRow
                          ref={shareWindowRowRef}
                          icon="macwindow"
                          text={gt`Share a window…`}
                          label="Share a window"
                          hint="Opens the window chooser"
                          disabled={props.disabled}
                          onPress={openChooser}
                        />
                      ) : null}
                    </>
                  )}
                </>
              ) : null}
            </>
          ) : (
            <AppText className="px-3 py-2 text-sm text-white/75">
              {gt`No windows are available.`}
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
  readonly displayNumber?: string | undefined;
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
          numberOfLines={props.icon === "macwindow" ? 2 : 1}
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
  const [lastLiveOfferId, setLastLiveOfferId] = useState<string | undefined>(undefined);
  if (liveOfferId !== undefined && liveOfferId !== lastLiveOfferId) setLastLiveOfferId(liveOfferId);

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
      closed: pages.length > 0 && liveOfferId === undefined && lastLiveOfferId !== undefined,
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
