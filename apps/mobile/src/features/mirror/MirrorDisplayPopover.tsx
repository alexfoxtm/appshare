/**
 * The display popover: an anchored card in the in-window `OverlayPortal`.
 *
 * Sections in order: Screens (named displays or the default start action),
 * Window (when offered: current, siblings, and a chooser), Spaces (only from
 * a native capability, ownership and a valid current host offer), and the
 * iOS-only "Split at fold" toggle while the crease reports no angle. The
 * contract forbids resizing the Mac from the viewer. The window list keeps
 * window focus (no RN Modal), so the keyboard stays up while choosing.
 *
 * Round 2: chooser rows each carry their own offer (choice ids are
 * offer-scoped), rows act only on `ready` offers, and the card answers the
 * assistive escape gesture. The selected ring uses the theme token.
 *
 * Round 3: the card head carries the title and the one close control (the
 * scrim leaves the reading order while it exists), the container reads as a
 * dialog instead of a menu, and closing the window chooser returns focus to
 * its "Share a window…" row. The head close is never disabled by an action in
 * flight: dismissal is not cancellation. The chooser restore is fenced by its
 * own instance, the live route and the row's actual positive-area visibility,
 * so a pick, a late native callback or a reopened chooser cannot steal focus.
 *
 * Round 4: a ready window offer lists its choices right in the card (no
 * extra chooser step while the Mac's offer is already shareable), keyed off
 * the live offer itself — both native publishers send offered:false beside
 * a ready window.offer. Inline rows carry the same pick-time validation —
 * live offer id, ready phase, live opening and current window epoch — and a
 * superseded offer refuses with an honest notice. The card also names its
 * window states (loading, empty, refused) instead of an empty list.
 * Displays preselect the Mac's remembered pick without ever sharing it
 * automatically.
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
import { SymbolView } from "../../components/ui/AppSymbol";
import { GlassSurface } from "../../components/ui/GlassSurface";
import { ListToggleRow } from "../../components/ui/ListToggleRow";
import { OverlayPortal } from "../../components/ui/OverlayPortal";
import { RowPressable } from "../../components/ui/RowPressable";
import { Sheet } from "../../components/ui/Sheet";
import type {
  HostSettings,
  QualityField,
  Sources,
  Spaces,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import { describeControlLabel } from "./mirrorCopy";
import type { MirrorControlLabel } from "./mirrorControlLabel";
import { flattenOfferPages, isOfferActionable, type WindowOfferPage } from "./mirrorOffers.ts";
import { MirrorKeyRow } from "./MirrorKeyRow";
import { MirrorQualitySection } from "./MirrorQualitySection";
import type { MirrorQualityMemory } from "../../lib/mirrorQualityMemory";
import { MirrorSpacesRow } from "./MirrorSpacesRow";
import type { MirrorSpaceAdmission, MirrorSpaceRequest } from "./mirrorSpaces.ts";
import { canRestoreChooserFocus } from "./popoverDismiss.ts";

/** Icon-only controls keep a 44 pt / 48 dp target (the capsule's rule). */
const HIT_TARGET = "min-h-[44px] min-w-[44px] android:min-h-[48px] android:min-w-[48px]";

export function MirrorDisplayPopover(props: {
  readonly cardStyle: ViewStyle;
  readonly sources: Sources;
  /**
   * The session's honest input label for the shared picture, or null before
   * one is shared. It only restates the Mac's grant and readiness; the card
   * offers no control action of its own.
   */
  readonly controlLabel: MirrorControlLabel | null;
  readonly windowEpoch: number;
  readonly getWindowEpoch: () => number;
  readonly currentDisplayId?: string;
  /**
   * The last display this Mac shared, for preselection only. The card marks
   * the remembered row selected when nothing is shared yet; opening the card
   * never shares it automatically.
   */
  readonly rememberedDisplayId?: string;
  readonly currentWindowLabel: string | null;
  readonly unavailableNotice: string | null;
  readonly showSplitToggle: boolean;
  readonly splitAtFold: boolean;
  readonly onSplitChange: (value: boolean) => void;
  /** While an action is in flight the rows refuse new taps (no stacking). */
  readonly disabled: boolean;
  /**
   * The live window offer from the session. Rows whose offerId matches are
   * re-gated to its phase, and a new offerId refetches page 0 — a page that
   * arrived `pending` must not stay disabled after the Mac makes it `ready`,
   * and a superseded `ready` row must not stay tappable.
   */
  readonly liveOffer?: WindowOffer;
  /**
   * The host's Spaces offer for the shown display and the native capability
   * to select one. Both are optional: an older native build sends neither,
   * and the row then stays absent rather than disabled or guessed.
   */
  readonly spaces?: Spaces;
  readonly canSelectSpaces?: boolean;
  /** Opaque native ownership identity; never the control grant itself. */
  readonly spacesOwnership?: string;
  /**
   * Stream quality, from the Mac's own host settings. Absent on a native
   * build without them; the section is also absent until the Mac sends one.
   */
  readonly quality?: {
    readonly settings: HostSettings | null;
    readonly busy: boolean;
    readonly note: string | null;
    readonly change: (bitrate: number | null) => Promise<unknown>;
    /** Whether this build can change one field at a time (frame rate, resolution). */
    readonly fields?: boolean;
    /** One row's change; null returns that field to Auto. */
    readonly changeField?: (field: QualityField, value: number | null) => Promise<unknown>;
    /** This device's remembered pick per row, a preselection only. */
    readonly remembered?: MirrorQualityMemory;
  };
  /** Owner-bound handoff for a captured selection; no input is sent here. */
  readonly onSelectSpace?: (
    request: MirrorSpaceRequest,
  ) => MirrorSpaceAdmission | Promise<MirrorSpaceAdmission>;
  /**
   * The compact key row, present only while a control grant is active and
   * this build can send HID taps. Absent hides the whole section; a press
   * never asks the Mac for control.
   */
  readonly keys?: {
    readonly disabled: boolean;
    readonly onPress: (usage: number) => void;
  };
  readonly onShareScreen: (displayId?: string, label?: string) => void;
  readonly onRequestWindow: (() => void) | null;
  readonly onShareWindowId: (windowId: number) => void;
  readonly onShareWindowChoice: (opts: { offerId: string; choiceId: string }) => void;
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
  // The row lives inside the card's 12 pt content padding.
  const rowWidth =
    typeof props.cardStyle.width === "number" ? Math.max(0, props.cardStyle.width - 24) : 0;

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
      requestAnimationFrame(() => {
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

  return (
    <OverlayPortal>
      <GlassSurface
        glassEffectStyle="regular"
        role="dialog"
        accessibilityViewIsModal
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
          {/* A label, not an affordance: it names the Mac's actual grant and
              the known reason for a view-only picture, and has no press. */}
          {props.controlLabel !== null ? <ControlAccessLabel label={props.controlLabel} /> : null}
        </View>
        <ScrollView
          ref={scrollRef}
          showsVerticalScrollIndicator
          contentContainerStyle={{ padding: 12, paddingBottom: Math.max(insets.bottom, 12) }}
        >
          {props.unavailableNotice ? (
            <AppText className="px-2 py-3 text-sm text-foreground-muted">
              {props.unavailableNotice}
            </AppText>
          ) : (
            <View className="gap-4">
              {screen.offered && (screen.displays.length > 0 || showDefaultScreenAction) ? (
                <View className="gap-2">
                  <AppText className="px-2 text-xs font-t3-bold uppercase text-foreground-muted">
                    Screens
                  </AppText>
                  {showDefaultScreenAction ? (
                    <RowPressable
                      accessibilityRole="button"
                      accessibilityLabel={startScreenMirrorLabel}
                      disabled={props.disabled}
                      onPress={() => props.onShareScreen()}
                      className="items-center rounded-2xl border border-border px-4 py-3"
                    >
                      <AppText className="text-base font-t3-medium text-foreground">
                        {startScreenMirrorLabel}
                      </AppText>
                    </RowPressable>
                  ) : null}
                  {screen.displays.map((display) => {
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
                      <RowPressable
                        key={display.id}
                        accessibilityRole="button"
                        accessibilityLabel={`${label}${selected ? ", selected" : ""}`}
                        accessibilityState={{ selected }}
                        disabled={props.disabled}
                        onPress={() => props.onShareScreen(display.id, label)}
                        className={
                          selected
                            ? "rounded-2xl border-2 border-primary bg-secondary px-4 py-3"
                            : "rounded-2xl bg-secondary px-4 py-3"
                        }
                      >
                        <View className="flex-row items-center gap-3">
                          <SymbolView
                            name="desktopcomputer"
                            size={22}
                            tintColorClassName="accent-secondary-foreground"
                          />
                          <AppText
                            numberOfLines={1}
                            className="flex-1 text-base font-t3-medium text-secondary-foreground"
                          >
                            {label}
                          </AppText>
                        </View>
                      </RowPressable>
                    );
                  })}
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
                        accessibilityLabel={`Share ${choice.app}, ${choice.title}`}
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

              <MirrorQualitySection
                settings={props.quality?.settings ?? null}
                busy={props.quality?.busy ?? false}
                disabled={props.disabled}
                note={props.quality?.note ?? null}
                onChange={(bitrate) => void props.quality?.change(bitrate)}
                fields={props.quality?.fields}
                onChangeField={
                  props.quality?.changeField
                    ? (field, value) => void props.quality?.changeField?.(field, value)
                    : undefined
                }
                remembered={props.quality?.remembered}
              />

              <MirrorSpacesRow
                spaces={props.spaces}
                canSelect={props.canSelectSpaces}
                ownership={props.spacesOwnership}
                onSelect={props.onSelectSpace}
                availableWidth={rowWidth}
              />

              {props.keys ? (
                <View className="gap-2">
                  <AppText className="px-2 text-xs font-t3-bold uppercase text-foreground-muted">
                    {gt`Keys`}
                  </AppText>
                  <MirrorKeyRow disabled={props.keys.disabled} onPress={props.keys.onPress} />
                </View>
              ) : null}

              {props.showSplitToggle ? (
                <ListToggleRow
                  label="Split at fold"
                  description="Put the picture above the crease while the hinge reports no angle."
                  value={props.splitAtFold}
                  onValueChange={props.onSplitChange}
                />
              ) : null}
            </View>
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
 * The input label: one short line, filled only for an active grant. It is
 * plain text for assistive tech too - no button role and no press handler,
 * so it can never read as something that grants or asks for control.
 */
function ControlAccessLabel(props: { readonly label: MirrorControlLabel }) {
  const text = describeControlLabel(props.label);
  const active = props.label.mode === "control";
  return (
    <View className="flex-row pb-1">
      <View
        accessible
        accessibilityRole="text"
        accessibilityLabel={text}
        className={[
          "max-w-full flex-row items-center self-start rounded-full px-2.5 py-1",
          active ? "bg-primary" : "bg-secondary",
        ].join(" ")}
      >
        <AppText
          numberOfLines={2}
          className={[
            "shrink text-xs font-t3-bold",
            active ? "text-primary-foreground" : "text-secondary-foreground",
          ].join(" ")}
        >
          {text}
        </AppText>
      </View>
    </View>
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
  const liveOfferId = props.liveOffer?.offerId;

  const fetchPage = (page: number, reset: boolean) => {
    if (!props.isLive()) return;
    setLoading(true);
    void props.requestWindowChoices({ page }).then((offer) => {
      if (!props.isLive()) return;
      const next: WindowOfferPage = {
        offerId: offer.offerId,
        phase: offer.phase,
        choices: offer.choices,
      };
      setPages((prev) => (reset ? [next] : [...prev, next]));
      setPageCount(offer.pageCount);
      setLoading(false);
    });
  };

  // Initial open and every later offer: page 0 of the current offer.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- pager (re)loads page 0 on open and on offer change
  useEffect(() => {
    fetchPage(0, true);
  }, [liveOfferId]);

  const loadedPages = pages.length;
  const loadMore = () => {
    if (loading || loadedPages >= pageCount) return;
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

  return (
    <Sheet title="Share a window" onClose={props.onClose}>
      <ScrollView contentContainerStyle={{ padding: 16, gap: 8 }}>
        {loading && rows.length === 0 ? (
          <ActivityIndicator accessibilityLabel="Loading windows" />
        ) : rows.length === 0 ? (
          <AppText className="px-2 py-3 text-sm text-foreground-muted">
            No windows are offered right now.
          </AppText>
        ) : (
          rows.map((row) => {
            const actionable = isOfferActionable(row.phase);
            return (
              <RowPressable
                key={`${row.offerId}:${row.choice.id}`}
                accessibilityRole="button"
                accessibilityLabel={
                  actionable
                    ? `Share ${row.choice.app}, ${row.choice.title}`
                    : `${row.choice.app}, ${row.choice.title} (not ready)`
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
          })
        )}
        {!hasActionable && !loading && rows.length > 0 ? (
          <AppText className="px-2 py-1 text-xs text-foreground-muted">
            The Mac has not made these windows ready to share yet.
          </AppText>
        ) : null}
        {loadedPages < pageCount ? (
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
