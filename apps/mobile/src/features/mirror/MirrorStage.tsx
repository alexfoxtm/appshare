/**
 * The Mirror stage: full-window letterbox, picture slot, deck slot, control
 * capsule, display popover and posture observers — the tree from the design
 * receipt, drawn with AppShare's own tokens.
 *
 * Gesture ownership: the stage is `pointerEvents="box-none"` so only drawn
 * chrome takes touches; everything else goes to the native view, which owns
 * pinch and input (contract §1 rule 7). The capsule never sits within 16pt
 * of the bottom system gesture area (`bottom >= max(safe.bottom, 12) + 12`).
 */

import { useEffect, useMemo, useRef, useState } from "react";
import {
  AccessibilityInfo,
  BackHandler,
  Platform,
  Pressable,
  View,
  useWindowDimensions,
  type ViewStyle,
} from "react-native";
import { useKeyboardState } from "react-native-keyboard-controller";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { NativeLayoutObserver } from "../../native/NativeLayoutObserver";
import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import { AppText } from "../ui/AppText";
import type { AppShareMirrorViewHandle } from "../../../modules/appshare-mirror/src/index.ts";
import { getAppShareMirrorView } from "../../../modules/appshare-mirror/src/index.ts";
import {
  MIRROR_CAPSULE_HEIGHT,
  MIRROR_CAPSULE_IDLE_MS,
  MirrorControlCapsule,
} from "./MirrorControlCapsule";
import { MirrorDisplayPopover } from "./MirrorDisplayPopover";
import { deriveMirrorLayout } from "./mirrorLayout.ts";
import { useMirrorPosture } from "./useMirrorPosture";
import { useMirrorSession } from "./useMirrorSession";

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

export function MirrorStage(props: { readonly macId: string; readonly onClose: () => void }) {
  const { width, height } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const keyboardHeight = useKeyboardState((state) => (state.isVisible ? state.height : 0));
  const screenReader = useScreenReaderEnabled();

  const [localMetrics, setLocalMetrics] = useState<NativeLayoutMetrics | null>(null);
  const hinge = useMirrorPosture(localMetrics);
  const [splitAtFold, setSplitAtFold] = useState(true);
  const [popoverOpen, setPopoverOpen] = useState(false);
  const [chromeVisible, setChromeVisible] = useState(true);
  const [fitAvailable, setFitAvailable] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);

  const session = useMirrorSession(props.macId);
  const viewRef = useRef<AppShareMirrorViewHandle | null>(null);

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
  }, [idleable, session.share, fitAvailable, popoverOpen]);

  useEffect(() => {
    if (!popoverOpen) return;
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      setPopoverOpen(false);
      return true;
    });
    return () => subscription.remove();
  }, [popoverOpen]);

  const MirrorView = useMemo(() => {
    try {
      return getAppShareMirrorView();
    } catch {
      return null;
    }
  }, []);

  const displayName = useMemo(() => {
    const { screen } = session.sources;
    const current = screen.displays.find((d) => d.id === screen.currentDisplayId);
    if (current) return current.name;
    if (screen.displays[0]) return screen.displays[0].name;
    if (session.share?.phase === "sharing" && session.share.target === "window") {
      return session.share.app;
    }
    return "Display";
  }, [session.sources, session.share]);

  const currentWindowLabel =
    session.share?.phase === "sharing" && session.share.target === "window"
      ? `${session.share.app} — ${session.share.title}`
      : null;

  const shareTitle =
    session.share?.phase === "sharing"
      ? session.share.target === "window"
        ? `${session.share.app} ${session.share.title}`
        : displayName
      : "";

  const macName =
    session.connection?.phase === "connected" ? session.connection.macName : props.macId;

  const interact = () => {
    if (idleable) setChromeVisible(true);
  };

  const handleFit = () => {
    void viewRef
      .current?.fit({ animated: true })
      .then(() => {
        if (screenReader) AccessibilityInfo.announceForAccessibility("Fit");
      })
      .catch((error: unknown) => {
        setNotice(error instanceof Error ? error.message : "Fit is not available right now.");
      });
  };

  const showSplitToggle =
    Platform.OS === "ios" && hinge?.orientation === "horizontal" && hinge.bent === null;

  const popoverCardStyle: ViewStyle = useMemo(() => {
    const bounds = layout.popoverBounds;
    const cardWidth = Math.min(360, Math.max(0, bounds.width - 32));
    const cardHeight = Math.min(480, Math.max(0, bounds.height - 24));
    if (layout.capsule.mode === "docked") {
      return {
        position: "absolute",
        left: bounds.x + 16,
        top: bounds.y + MIRROR_CAPSULE_HEIGHT + 12,
        width: cardWidth,
        maxHeight: Math.max(0, bounds.height - MIRROR_CAPSULE_HEIGHT - 24),
      };
    }
    return {
      position: "absolute",
      left: Math.max(bounds.x + 16, bounds.x + (bounds.width - cardWidth) / 2),
      bottom: layout.capsule.bottom + MIRROR_CAPSULE_HEIGHT + 12,
      width: cardWidth,
      maxHeight: cardHeight,
    };
  }, [layout]);

  const capsuleAlign =
    layout.posture === "book"
      ? layout.popoverBounds.x > 16
        ? "flex-end"
        : "flex-start"
      : "center";

  return (
    <View collapsable={false} pointerEvents="box-none" className="flex-1 bg-black">
      {/* Screen-reader order: capsule first, then the picture. */}
      <View
        collapsable={false}
        pointerEvents="box-none"
        style={{ zIndex: 10 }}
        className="absolute inset-0"
      >
        {layout.capsule.mode === "docked" && layout.deckRect ? (
          <View
            collapsable={false}
            pointerEvents="box-none"
            style={{
              position: "absolute",
              left: layout.deckRect.x,
              top: layout.deckRect.y,
              width: layout.deckRect.width,
              height: layout.deckRect.height,
            }}
            className="items-center pt-2"
          >
            {chromeVisible ? (
              <MirrorControlCapsule
                displayName={displayName}
                macName={macName}
                fitAvailable={fitAvailable}
                labels={layout.capsule.labels}
                docked
                maxWidth={layout.capsule.maxWidth}
                onOpenDisplay={() => {
                  interact();
                  setPopoverOpen((open) => !open);
                }}
                onFit={() => {
                  interact();
                  handleFit();
                }}
                onDisconnected={props.onClose}
                onDisconnectError={setNotice}
                disconnect={session.stopAndDisconnect}
              />
            ) : null}
          </View>
        ) : (
          <View
            collapsable={false}
            pointerEvents="box-none"
            style={{ position: "absolute", left: 0, right: 0, bottom: layout.capsule.bottom, alignItems: capsuleAlign }}
            className="px-4"
          >
            {chromeVisible ? (
              <MirrorControlCapsule
                displayName={displayName}
                macName={macName}
                fitAvailable={fitAvailable}
                labels={layout.capsule.labels}
                docked={false}
                maxWidth={layout.capsule.maxWidth}
                onOpenDisplay={() => {
                  interact();
                  setPopoverOpen((open) => !open);
                }}
                onFit={() => {
                  interact();
                  handleFit();
                }}
                onDisconnected={props.onClose}
                onDisconnectError={setNotice}
                disconnect={session.stopAndDisconnect}
              />
            ) : (
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="Show mirror controls"
                onPress={() => setChromeVisible(true)}
                style={{ width: 48, height: 48, alignSelf: "center" }}
                className="items-center justify-center"
              >
                <View className="h-1.5 w-10 rounded-full bg-white/70" />
              </Pressable>
            )}
          </View>
        )}

        {notice ?? session.error ? (
          <View
            collapsable={false}
            pointerEvents="box-none"
            style={{ position: "absolute", left: 16, right: 16, top: insets.top + 8 }}
          >
            <View className="rounded-2xl bg-danger px-4 py-3">
              <AppText className="text-sm font-t3-medium text-danger-foreground">
                {notice ?? session.error}
              </AppText>
            </View>
          </View>
        ) : null}

        {popoverOpen ? (
          <>
            <Pressable
              accessibilityRole="button"
              accessibilityLabel="Close display options"
              onPress={() => setPopoverOpen(false)}
              style={{ position: "absolute", left: 0, right: 0, top: 0, bottom: 0 }}
            />
            <MirrorDisplayPopover
              cardStyle={popoverCardStyle}
              sources={session.sources}
              currentDisplayId={session.sources.screen.currentDisplayId}
              currentWindowLabel={currentWindowLabel}
              unavailableNotice={session.unavailableNotice}
              showSplitToggle={showSplitToggle}
              splitAtFold={splitAtFold}
              onSplitChange={setSplitAtFold}
              onShareScreen={(displayId) => {
                void session.shareScreen(displayId).then((message) => {
                  if (message !== null) {
                    setNotice(message);
                    return;
                  }
                  AccessibilityInfo.announceForAccessibility(`Sharing ${displayName}`);
                });
              }}
              onShareWindowId={(windowId) => {
                void session.shareWindowId(windowId).then((message) => {
                  if (message !== null) setNotice(message);
                });
              }}
              onShareWindowChoice={() => {
                // Choice shares land through the sibling window-offer lane;
                // kept as a typed slot so the parity lane has a place for it.
                setNotice("Window offers are handled by the connection lane.");
              }}
              requestWindowChoices={session.requestWindowChoices}
              onClose={() => setPopoverOpen(false)}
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
        {MirrorView ? (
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
          <View className="flex-1 items-center justify-center px-8">
            <AppText className="text-center text-sm text-white/70">
              The mirror view is not available in this build yet. The layout above follows the
              connected session; the native picture lands with the bridge lane.
            </AppText>
          </View>
        )}
      </View>

      {/* Posture observers take no touches. Restored in this file's scope so
          the viewer works with or without the global metrics provider. */}
      <View collapsable={false} pointerEvents="none" className="absolute inset-0">
        <NativeLayoutObserver onChange={setLocalMetrics} />
      </View>
    </View>
  );
}
