/**
 * The Mirror stage: full-window letterbox, picture slot, deck slot, control
 * capsule, display popover and posture observers — the tree from the design
 * receipt, drawn with AppShare's own tokens.
 *
 * Gesture ownership: the stage is `pointerEvents="box-none"` so only drawn
 * chrome takes touches; everything else goes to the native view, which owns
 * pinch and input (contract §1 rule 7). The capsule never sits within 16pt
 * of the bottom system gesture area (`bottom >= max(safe.bottom, 12) + 12`).
 *
 * Round 2: the route owns Back lifecycle while its session is live — the
 * iOS edge swipe is disabled on this screen (it would steal one-finger Mac
 * drags), and any navigation away passes the same scoped Disconnect
 * confirmation. An already closed, failed or replaced session never blocks
 * escape. The picture and Fit unmount when the share is not active; closed
 * and ended states show a reason with an exit action.
 */

import { useEffect, useMemo, useRef, useState } from "react";
import {
  AccessibilityInfo,
  ActivityIndicator,
  BackHandler,
  findNodeHandle,
  Platform,
  Pressable,
  View,
  useWindowDimensions,
  type ViewStyle,
} from "react-native";
import type { ElementRef } from "react";
import { useNavigation } from "@react-navigation/native";
import { useKeyboardState } from "react-native-keyboard-controller";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AndroidHingeObserver, type Hinge } from "../../native/AndroidHingeObserver";
import { NativeLayoutObserver } from "../../native/NativeLayoutObserver";
import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import { AppText } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { SymbolView } from "../../components/ui/AppSymbol";
import * as Dialog from "../../components/ui/Dialog";
import { GlassSurface } from "../../components/ui/GlassSurface";
import type {
  AppShareMirrorViewHandle,
} from "../../../modules/appshare-mirror/src/index.ts";
import {
  getOptionalAppShareMirrorView,
  isMirrorError,
} from "../../../modules/appshare-mirror/src/index.ts";
import {
  describeDisplayButton,
  describeShareTarget,
  isConnectionActionable,
} from "./mirrorGuards.ts";
import {
  MIRROR_CAPSULE_HEIGHT,
  MIRROR_CAPSULE_IDLE_MS,
  MIRROR_DOCKED_TOP_PAD,
  MirrorControlCapsule,
} from "./MirrorControlCapsule";
import { MirrorDisplayPopover } from "./MirrorDisplayPopover";
import { deriveMirrorLayout } from "./mirrorLayout.ts";
import {
  capsuleSpacesModel,
  isSpaceOwnership,
  type MirrorSpaceAdmission,
  type MirrorSpaceRequest,
} from "./mirrorSpaces.ts";
import {
  describeCloseReason,
  describeMirrorError,
  describeShareEndReason,
  mirrorStatusCopy,
} from "./mirrorCopy";
import { mirrorStatusModel, pendingShareStatus } from "./mirrorStatusModel";
import { useMirrorPosture } from "./useMirrorPosture";
import { useMirrorSession, type MirrorActionResult } from "./useMirrorSession";

function useScreenReaderEnabled(): boolean {
  const [enabled, setEnabled] = useState(false);
  useEffect(() => {
    let alive = true;
    void AccessibilityInfo.isScreenReaderEnabled().then((value) => {
      if (alive) setEnabled(value);
    });
    const subscription = AccessibilityInfo.addEventListener("screenReaderChanged", setEnabled);
    return () => {
      alive = false;
      subscription.remove();
    };
  }, []);
  return enabled;
}

export function MirrorStage(props: {
  readonly macId: string;
  /** The app and route are in front; a session connects only then. */
  readonly active: boolean;
  readonly isRouteActive: () => boolean;
  readonly onClose: () => void;
  /**
   * Owner-bound Spaces handoff. Absent in this lane: no native input is
   * enabled, so the Spaces affordance stays hidden even when a host offers
   * desktops. The native owner admits the request; this callback only hands
   * it over.
   */
  readonly onSelectSpace?: (
    request: MirrorSpaceRequest,
  ) => MirrorSpaceAdmission | Promise<MirrorSpaceAdmission>;
}) {
  const { width, height, fontScale } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const keyboardHeight = useKeyboardState((state) => (state.isVisible ? state.height : 0));
  const screenReader = useScreenReaderEnabled();
  const navigation = useNavigation();

  const [localMetrics, setLocalMetrics] = useState<NativeLayoutMetrics | null>(null);
  /** Stage-space Android crease; null after a clear event, never stale. */
  const [androidHinge, setAndroidHinge] = useState<Hinge | null>(null);
  const hinge = useMirrorPosture(localMetrics, androidHinge);
  const [splitAtFold, setSplitAtFold] = useState(true);
  const [popoverOpen, setPopoverOpen] = useState(false);
  const [chromeVisible, setChromeVisible] = useState(true);
  const [tick, setTick] = useState(0);
  const [fitAvailable, setFitAvailable] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);

  const session = useMirrorSession(props.macId, props.active, props.isRouteActive);
  /** Getter-failure lines dismiss independently of action notices. */
  const [errorDismissed, setErrorDismissed] = useState(false);
  useEffect(() => {
    setErrorDismissed(false);
  }, [session.error]);
  const viewRef = useRef<AppShareMirrorViewHandle | null>(null);
  const displayRef = useRef<ElementRef<typeof Pressable> | null>(null);
  /** Set synchronously on a successful owned disconnect: the one navigation
      that follows must not re-confirm, even before React updates. */
  const leavingRef = useRef(false);
  /** Last known Mac name, so the dialog never shows a raw id on reconnect. */
  const lastMacNameRef = useRef<string | null>(null);

  const layout = useMemo(
    () =>
      deriveMirrorLayout({
        window: { width, height },
        safeArea: { top: insets.top, bottom: insets.bottom, left: insets.left, right: insets.right },
        hinge,
        screenReader,
        keyboardHeight,
        splitAtFold,
      }),
    [width, height, insets, hinge, screenReader, keyboardHeight, splitAtFold],
  );

  const actionable =
    session.connection !== null &&
    "owner" in session.connection &&
    session.connection.owner !== undefined &&
    isConnectionActionable(session.connection, props.macId);
  const foreignMac =
    session.connection !== null &&
    session.connection.phase !== "idle" &&
    session.connection.macId !== props.macId;
  const closedReason =
    session.connection?.phase === "closed" ? (session.connection.reason ?? "closed") : null;
  const shareActive =
    session.share?.phase === "starting" ||
    session.share?.phase === "sharing" ||
    session.share?.phase === "switching";
  const shareEnded = session.share?.phase === "ended";
  // Keep errors dismissible while an owned connection still has controls.
  const showChrome = props.active && actionable && !session.loading && !foreignMac;
  const bannerError = showChrome && session.error !== null && !errorDismissed;
  const showPicture = showChrome && shareActive;
  const showFit = showPicture && fitAvailable;

  const displayName = useMemo(
    () => describeDisplayButton(session.share, session.sources),
    [session.share, session.sources],
  );
  const currentWindowLabel =
    session.share?.phase === "sharing" && session.share.target === "window"
      ? `${session.share.app} — ${session.share.title}`
      : null;
  const shareTitle = useMemo(
    () => describeShareTarget(session.share, session.sources),
    [session.share, session.sources],
  );
  const macName =
    session.connection?.phase === "connected" && session.connection.macId === props.macId
      ? session.connection.macName
      : (lastMacNameRef.current ?? props.macId);

  useEffect(() => {
    if (session.connection?.phase === "connected" && session.connection.macId === props.macId) {
      lastMacNameRef.current = session.connection.macName;
    }
  }, [session.connection, props.macId]);
  const fitLabel =
    session.share?.phase === "sharing" && session.share.target === "window"
      ? "Fit window"
      : "Fit screen";

  const closedReasonText = describeCloseReason(closedReason);
  const shareEndedReason = describeShareEndReason(
    session.share?.phase === "ended" ? (session.share.reason ?? "ended") : null,
  );
  // Not memoized: the copy resolves in the language on screen at call time.
  const status = mirrorStatusModel({
    loading: session.loading,
    connection: session.connection,
    share: session.share,
    error: showChrome ? null : session.error,
    foreignMac,
    closedReason: closedReasonText,
    shareEndedReason,
  });

  // Latest session for the removal guard below (the guard must not go stale).
  const sessionRef = useRef(session);
  const macNameRef = useRef(macName);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- keeps the navigation guard on the current session
  useEffect(() => {
    sessionRef.current = session;
    macNameRef.current = macName;
  });

  // Leaving the route while this route owns a live session goes through the
  // same scoped Disconnect confirmation. The one navigation that follows a
  // successful owned disconnect is allowed without re-confirmation, even
  // before React updates. Leaving this Mac's connecting or closed-willRetry
  // state cleans up quietly without a dialog; an idle, foreign, failed or
  // already-closed session never blocks escape and never starts teardown.
  useEffect(() => {
    const unsubscribe = navigation.addListener("beforeRemove", (e) => {
      if (leavingRef.current) return;
      const conn = sessionRef.current.connection;
      if (
        !isConnectionActionable(conn, props.macId) ||
        conn === null ||
        !("owner" in conn) ||
        !conn.owner
      ) {
        return;
      }
      e.preventDefault();
      const token = sessionRef.current.captureToken();
      Dialog.confirm({
        title: `Disconnect from ${macNameRef.current}?`,
        confirmText: "Disconnect",
        destructive: true,
        onConfirm: () => {
          void sessionRef.current.stopAndDisconnect(token).then((message) => {
            if (message !== null) {
              setNotice(message);
              return;
            }
            leavingRef.current = true;
            navigation.dispatch(e.data.action);
          });
        },
      });
    });
    return unsubscribe;
  }, [navigation, props.macId]);

  // A dead share or connection clears transient chrome state.
  useEffect(() => {
    if (!shareActive) setFitAvailable(false);
    if (!actionable) setPopoverOpen(false);
  }, [shareActive, actionable]);

  const idleable =
    layout.capsule.mode === "floating" &&
    layout.posture !== "laptop" &&
    !popoverOpen &&
    !screenReader;

  useEffect(() => {
    if (!idleable) {
      setChromeVisible(true);
      return;
    }
    setChromeVisible(true);
    const timer = setTimeout(() => setChromeVisible(false), MIRROR_CAPSULE_IDLE_MS);
    return () => clearTimeout(timer);
  }, [idleable, tick, session.share, fitAvailable, popoverOpen]);

  // Android hardware back closes the popover; the route itself is guarded by
  // beforeRemove above. Escape on assistive tech is on the popover card.
  useEffect(() => {
    if (!popoverOpen) return;
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      closePopover();
      return true;
    });
    return () => subscription.remove();
  }, [popoverOpen]);

  const MirrorView = useMemo(getOptionalAppShareMirrorView, []);

  // The chip belongs over the native view only: without it the fallback panel
  // states the same line, and the status must never be drawn twice.
  const showPendingStatus =
    showPicture && MirrorView !== null && pendingShareStatus(session.share);

  const restoreDisplayFocus = () => {
    try {
      const tag = findNodeHandle(displayRef.current);
      if (typeof tag === "number") AccessibilityInfo.setAccessibilityFocus(tag);
    } catch {
      // Best effort: no focus API, no trap. The popover still closes.
    }
  };

  const closePopover = () => {
    setPopoverOpen(false);
    restoreDisplayFocus();
  };

  const interact = () => {
    if (idleable) {
      setChromeVisible(true);
      setTick((value) => value + 1);
    }
  };

  const announceConfirmed = ({ confirmed, token }: Extract<MirrorActionResult, { ok: true }>) => {
    if (screenReader && confirmed?.phase === "sharing" && session.isActionCurrent(token)) {
      AccessibilityInfo.announceForAccessibility(
        `Sharing ${describeShareTarget(confirmed, sessionRef.current.sources)}`,
      );
    }
  };

  const exitAfterDisconnect = () => {
    leavingRef.current = true;
    props.onClose();
  };

  const handleFit = () => {
    void viewRef
      .current?.fit({ animated: true })
      .then(() => {
        if (screenReader) AccessibilityInfo.announceForAccessibility("Fit");
      })
      .catch((error: unknown) => {
        // Newer bases normalize rejections to plain {code, message} objects;
        // the code picks fixed local copy, never the bridge message.
        setNotice(
          isMirrorError(error)
            ? describeMirrorError(error.code)
            : "Fit is not available right now.",
        );
      });
  };

  const showSplitToggle =
    Platform.OS === "ios" && hinge?.orientation === "horizontal" && hinge.bent === null;

  const popoverCardStyle: ViewStyle = useMemo(() => {
    const bounds = layout.popoverBounds;
    const cardWidth = Math.min(360, Math.max(0, bounds.width - 32));
    if (layout.capsule.mode === "docked" && layout.deckRect) {
      // 12pt gap below the docked controls; scrolls inside a short deck.
      const cardTop = layout.deckRect.y + MIRROR_DOCKED_TOP_PAD + MIRROR_CAPSULE_HEIGHT + 12;
      return {
        position: "absolute",
        left: bounds.x + 16,
        top: cardTop,
        width: cardWidth,
        maxHeight: Math.max(0, bounds.y + bounds.height - cardTop),
      };
    }
    // Clamp to the space above the capsule anchor so a long list never
    // extends past the safe top, in landscape or with the keyboard up.
    const anchorTop = height - layout.capsule.bottom - MIRROR_CAPSULE_HEIGHT - 12;
    return {
      position: "absolute",
      left: Math.max(bounds.x + 16, bounds.x + (bounds.width - cardWidth) / 2),
      bottom: layout.capsule.bottom + MIRROR_CAPSULE_HEIGHT + 12,
      width: cardWidth,
      maxHeight: Math.max(0, anchorTop - Math.max(bounds.y, insets.top)),
    };
  }, [layout, height, insets.top]);

  // Book posture: the wrapper lives inside the actual side rectangle using
  // the layout's hinge-derived side — never full-width alignment.
  const floatingBounds =
    layout.posture === "book"
      ? { left: layout.popoverBounds.x, width: layout.popoverBounds.width }
      : { left: 0, width };

  // Large type scales past AX1 drop the capsule labels to protect the 44pt
  // targets; the design's "More" overflow stays a later round.
  const showLabels = layout.capsule.labels && fontScale < 1.5;

  // The capsule shortcut keeps the conservative R1 policy (labels shown,
  // normal type scale) AND must prove from this pane's own width that the
  // extra control does not crowd Disconnect, Display or Fit. The model is the
  // single stage decision, so a test covers the policy, not just arithmetic.
  const spacesOwnership = session.sources.screen.spacesOwnership;
  const canSelectSpaces =
    session.sources.screen.canSelectSpaces === true &&
    props.onSelectSpace !== undefined &&
    isSpaceOwnership(spacesOwnership);
  const capsuleSpaces =
    capsuleSpacesModel({
      spaces: session.sources.screen.spaces,
      canSelect: session.sources.screen.canSelectSpaces,
      ownership: spacesOwnership,
      receiver: props.onSelectSpace !== undefined,
      availableWidth: layout.capsule.maxWidth,
      labels: layout.capsule.labels,
      fontScale,
      fitAvailable: showFit,
    }) ?? undefined;
  const capsuleSpacesControl =
    capsuleSpaces === undefined
      ? undefined
      : {
          ...capsuleSpaces,
          onOpen: () => {
            interact();
            setPopoverOpen(true);
          },
        };

  return (
    <View collapsable={false} pointerEvents="box-none" className="flex-1 bg-black">
      {/* Screen-reader order: capsule first, then the picture. */}
      <View
        collapsable={false}
        pointerEvents="box-none"
        style={{ zIndex: 10 }}
        className="absolute inset-0"
      >
        {showChrome && layout.capsule.mode === "docked" && layout.deckRect ? (
          <View
            collapsable={false}
            pointerEvents="box-none"
            style={{
              position: "absolute",
              left: layout.deckRect.x,
              top: layout.deckRect.y,
              width: layout.deckRect.width,
              height: layout.deckRect.height,
              paddingTop: MIRROR_DOCKED_TOP_PAD,
            }}
            className="items-center"
          >
            {chromeVisible ? (
              <MirrorControlCapsule
                displayName={displayName}
                macName={macName}
                fitAvailable={showFit}
                fitLabel={fitLabel}
                fitHint="Shows the whole picture"
                labels={showLabels}
                maxWidth={layout.capsule.maxWidth}
                acting={session.acting}
                disconnecting={session.disconnecting}
                displayButtonRef={displayRef}
                spaces={capsuleSpacesControl}
                captureToken={session.captureToken}
                onOpenDisplay={() => {
                  interact();
                  if (popoverOpen) closePopover();
                  else setPopoverOpen(true);
                }}
                onFit={() => {
                  interact();
                  handleFit();
                }}
                onDisconnected={exitAfterDisconnect}
                onDisconnectError={setNotice}
                disconnect={session.stopAndDisconnect}
              />
            ) : null}
          </View>
        ) : null}

        {showChrome && layout.capsule.mode === "floating" ? (
          <View
            collapsable={false}
            pointerEvents="box-none"
            style={{
              position: "absolute",
              left: floatingBounds.left,
              width: floatingBounds.width,
              bottom: layout.capsule.bottom,
            }}
            className="items-center px-4"
          >
            {chromeVisible ? (
              <MirrorControlCapsule
                displayName={displayName}
                macName={macName}
                fitAvailable={showFit}
                fitLabel={fitLabel}
                fitHint="Shows the whole picture"
                labels={showLabels}
                maxWidth={layout.capsule.maxWidth}
                acting={session.acting}
                disconnecting={session.disconnecting}
                displayButtonRef={displayRef}
                spaces={capsuleSpacesControl}
                captureToken={session.captureToken}
                onOpenDisplay={() => {
                  interact();
                  if (popoverOpen) closePopover();
                  else setPopoverOpen(true);
                }}
                onFit={() => {
                  interact();
                  handleFit();
                }}
                onDisconnected={exitAfterDisconnect}
                onDisconnectError={setNotice}
                disconnect={session.stopAndDisconnect}
              />
            ) : (
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="Show mirror controls"
                onPress={() => interact()}
                style={{ width: 48, height: 48, alignSelf: "center" }}
                className="items-center justify-center"
              >
                <View className="h-1.5 w-10 rounded-full bg-white/70" />
              </Pressable>
            )}
          </View>
        ) : null}

        {notice !== null || bannerError ? (
          <View
            collapsable={false}
            pointerEvents="box-none"
            style={{ position: "absolute", left: 16, right: 16, top: insets.top + 8 }}
          >
            <View
              pointerEvents="box-none"
              className="flex-row items-center gap-2 rounded-2xl bg-danger px-3 py-2"
            >
              <AppText
                pointerEvents="none"
                className="min-w-0 flex-1 text-sm font-t3-medium text-danger-foreground"
              >
                {notice ?? session.error}
              </AppText>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="Dismiss notice"
                onPress={() => {
                  setNotice(null);
                  setErrorDismissed(true);
                }}
                className="size-11 items-center justify-center rounded-full"
              >
                <SymbolView name="xmark" size={18} tintColorClassName="accent-danger-foreground" />
              </Pressable>
            </View>
          </View>
        ) : null}

        {popoverOpen && showChrome ? (
          <>
            <Pressable
              accessibilityLabel="Close display options"
              onPress={closePopover}
              style={{ position: "absolute", left: 0, right: 0, top: 0, bottom: 0 }}
            />
            <MirrorDisplayPopover
              cardStyle={popoverCardStyle}
              sources={session.sources}
              currentDisplayId={
                session.share?.phase === "sharing" && session.share.target === "screen"
                  ? (session.sources.screen.currentDisplayId ?? session.share.displayId)
                  : session.sources.screen.currentDisplayId
              }
              currentWindowLabel={currentWindowLabel}
              unavailableNotice={session.unavailableNotice}
              showSplitToggle={showSplitToggle}
              splitAtFold={splitAtFold}
              onSplitChange={setSplitAtFold}
              disabled={session.acting || session.disconnecting}
              liveOffer={session.sources.window.offer}
              spaces={session.sources.screen.spaces}
              canSelectSpaces={
                canSelectSpaces && !session.acting && !session.disconnecting
              }
              spacesOwnership={spacesOwnership}
              onSelectSpace={props.onSelectSpace}
              onShareScreen={(displayId) => {
                if (session.acting || session.disconnecting) return;
                void session.shareRoute({ target: "screen", displayId }).then((result) => {
                  if (!result.ok) {
                    setNotice(result.message);
                    return;
                  }
                  announceConfirmed(result);
                });
              }}
              onShareWindowId={(windowId) => {
                if (session.acting || session.disconnecting) return;
                void session.shareRoute({ target: "windowId", windowId }).then((result) => {
                  if (!result.ok) {
                    setNotice(result.message);
                    return;
                  }
                  announceConfirmed(result);
                });
              }}
              onShareWindowChoice={({ offerId, choiceId }) => {
                if (session.acting || session.disconnecting) return;
                void session.shareRoute({ target: "windowChoice", offerId, choiceId }).then((result) => {
                  if (!result.ok) {
                    setNotice(result.message);
                    return;
                  }
                  setPopoverOpen(false);
                  announceConfirmed(result);
                });
              }}
              requestWindowChoices={session.requestWindowChoices}
              onClose={closePopover}
            />
          </>
        ) : null}
      </View>

      <View
        collapsable={false}
        style={{
          position: "absolute",
          left: layout.pictureRect.x,
          top: layout.pictureRect.y,
          width: layout.pictureRect.width,
          height: layout.pictureRect.height,
        }}
      >
        {showPicture && MirrorView ? (
          <MirrorView
            ref={viewRef}
            startAt="fit"
            pinchEnabled
            accessible
            accessibilityLabel={shareTitle ? `Mac screen, ${shareTitle}` : "Mac screen"}
            accessibilityRole="image"
            onViewportChange={(event) => setFitAvailable(event.nativeEvent.fitAvailable)}
            onPictureReady={() => {
              if (screenReader) {
                AccessibilityInfo.announceForAccessibility(
                  shareTitle ? `Sharing ${shareTitle}` : "Mac screen ready",
                );
              }
            }}
            style={{ flex: 1 }}
          />
        ) : (
          <InactiveMirrorPanel
            title={
              showPicture && MirrorView === null
                ? mirrorStatusCopy.pictureUnavailable()
                : status.title
            }
            loading={session.loading}
            error={showChrome ? null : session.error}
            foreignMac={foreignMac}
            closedReason={closedReasonText}
            shareEnded={shareEnded}
            topInset={insets.top}
            onRetry={session.reload}
            onExit={props.onClose}
          />
        )}
        {showPendingStatus ? (
          <View
            pointerEvents="none"
            className="absolute inset-0 items-center justify-center px-6"
          >
            <GlassSurface
              glassEffectStyle="regular"
              className="max-w-full flex-row items-center px-4 py-2.5"
            >
              <AppText className="text-center text-base font-t3-medium text-foreground">
                {status.title}
              </AppText>
            </GlassSurface>
          </View>
        ) : null}
      </View>

      {/* Posture observers take no touches. Both mount at the stage root, so
          their view-space coordinates are the stage's: the observers never sit
          inside the picture slot that the hinge itself resizes, and a fold
          cannot shift the origin of the next report. The Android observer
          emits only while bent and clears on an empty event; the metrics
          observer stays the iOS path (and the null stub on Android). */}
      <View collapsable={false} pointerEvents="none" className="absolute inset-0">
        <NativeLayoutObserver onChange={setLocalMetrics} />
        <AndroidHingeObserver onChange={(next) => setAndroidHinge(next)} />
      </View>
    </View>
  );
}

function InactiveMirrorPanel(props: {
  readonly title: string;
  readonly loading: boolean;
  readonly error: string | null;
  readonly foreignMac: boolean;
  readonly closedReason: string | null;
  readonly shareEnded: boolean;
  readonly topInset: number;
  readonly onRetry: () => void;
  readonly onExit: () => void;
}) {
  return (
    <View
      collapsable={false}
      className="flex-1 items-center justify-center gap-4 px-8"
      style={{ paddingTop: props.topInset }}
    >
      {props.loading ? (
        <ActivityIndicator accessibilityLabel="Loading the mirror session" color="#ffffff" />
      ) : null}
      <AppText className="text-center text-lg text-white">{props.title}</AppText>
      {/* Loading always offers an exit: leaving never waits on hung getters,
          and the removal guard confirms owned sessions while letting foreign,
          idle or failed ones go without teardown. */}
      {props.loading ||
      props.foreignMac ||
      props.error !== null ||
      props.closedReason !== null ||
      props.shareEnded ? (
        <View className="flex-row gap-3">
          {!props.foreignMac &&
          !props.loading &&
          (props.error !== null || props.closedReason !== null) ? (
            <Button label="Retry" icon="arrow.clockwise" onPress={props.onRetry} />
          ) : null}
          <Button label="Back" icon="chevron.left" tone="secondary" onPress={props.onExit} />
        </View>
      ) : null}
    </View>
  );
}
