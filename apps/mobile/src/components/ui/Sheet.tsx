import { useGT } from "gt-react-native";
import { useId, useRef, useState } from "react";
import { Platform, useWindowDimensions, View, type LayoutChangeEvent } from "react-native";
import { SafeAreaProvider, SafeAreaView } from "react-native-safe-area-context";
import { FormSheet, ScreenStack } from "react-native-screens";
import { useResolveClassNames } from "uniwind";

import { nativeHeaderScrollEdgeEffects } from "../../native/StackHeader";
import { formSheetDetents } from "../../native/sheet-surface";
import { NativeHeader, NativeScreen } from "../../native/ThemedScreenStack";
import { AppText } from "./AppText";
import { Button } from "./Button";
import { DuoEdgeRail, DuoEdgeRailButton, useDuoEdgeRail, useDuoEdgeRailInset } from "./DuoEdgeRail";
import { SheetOpenContext, SheetRetiredContext } from "./SheetOpenContext";

const HEADER_SCROLL_EDGE_EFFECTS = nativeHeaderScrollEdgeEffects(Platform.OS, Platform.Version);

export type { SheetProps } from "./Sheet.types";
import type { SheetProps } from "./Sheet.types";

interface SheetBounds {
  readonly width: number;
  readonly height: number;
}

/** Native presentation. Scrollable children use automatic insets beneath the iOS header. */
export function Sheet(props: SheetProps) {
  const gt = useGT();
  const containerStyle = useResolveClassNames("bg-sheet");
  const { fontScale } = useWindowDimensions();
  const screenId = useId();
  const [isOpen, setIsOpen] = useState(true);
  // The sheet is its own presentation: the rail and the content reservation resolve
  // against the presented bounds at the current detent, never the window behind it.
  const [sheetBounds, setSheetBounds] = useState<SheetBounds | null>(null);
  const measureSheet = (event: LayoutChangeEvent) => {
    const { width, height } = event.nativeEvent.layout;
    if (width <= 0 || height <= 0) return;
    setSheetBounds((current) =>
      current?.width === width && current.height === height ? current : { width, height },
    );
  };
  // Native presentation phase: a swipe or a covering modal suspends the
  // content at will-disappear, did-appear brings it back, and only an actual
  // dismiss is final.
  const [phase, setPhase] = useState<"open" | "suspended" | "closed">("open");
  // Android accessibility text can outgrow the half-height sheet; keep the cap below 0.9.
  const initialDetent =
    Platform.OS === "android" && props.onAndroidCloseRequest
      ? Math.min(0.75, 0.5 * Math.max(1, fontScale))
      : 0.5;
  const presented = isOpen && !props.closing;
  const open = presented && phase === "open";
  // The caller hears about a dismissal once per mount, after the native
  // presentation is actually gone.
  const reported = useRef(false);
  // A temporary cover hides the content but keeps its native owner alive.
  const retired = !presented || phase === "closed";
  const close = () => {
    if (!props.dismissDisabled) setIsOpen(false);
  };
  // Every native dismissal retires the JS open state first. Android keeps
  // presenting while `isOpen` stays true, so a re-render before the parent
  // unmounts would otherwise bring the sheet back.
  const dismissed = () => {
    setPhase("closed");
    setIsOpen(false);
    if (reported.current) return;
    reported.current = true;
    props.onClose();
  };

  // On the Duo, Close moves to the sheet's edge rail unless the caller opts into the header action.
  const duoRail = useDuoEdgeRail() && Platform.OS === "ios";
  const railInset = useDuoEdgeRailInset(sheetBounds ?? undefined);
  const showSheetRail = duoRail && !props.onDuoHeaderCloseRequest;
  const content = (
    <SheetOpenContext value={open}>
      <SheetRetiredContext value={retired}>{props.children}</SheetRetiredContext>
    </SheetOpenContext>
  );

  return (
    <FormSheet
      isOpen={presented}
      detents={formSheetDetents(initialDetent, 0.9)}
      prefersGrabberVisible
      preventNativeDismiss={props.dismissDisabled}
      // The header keeps the title on top; on the Duo, Close is on the sheet's edge rail
      // unless the caller opts into the header action.
      prefersHorizontalBars
      nativeContainerStyle={containerStyle}
      onDismiss={dismissed}
      onNativeDismiss={dismissed}
      // A swipe starts disappearing before it is known whether it settles.
      // Suspending here releases the browse without forcing the close.
      onWillDisappear={() => setPhase((current) => (current === "closed" ? current : "suspended"))}
      onDidAppear={() => setPhase((current) => (current === "closed" ? current : "open"))}
      // A covering modal produces did-disappear too, so this only suspends.
      onDidDisappear={() => setPhase((current) => (current === "closed" ? current : "suspended"))}
    >
      {/* Flex children are not bounded by the FormSheet host, so pin to its edges. */}
      <View collapsable={false} className="absolute inset-0 bg-sheet" onLayout={measureSheet}>
        {/* Android's sheet dialog has no ReactRootView for a nested ScreenStack. */}
        {Platform.OS === "android" && props.onAndroidCloseRequest ? (
          <SafeAreaProvider>
            <SafeAreaView edges={["left", "right"]}>
              <View className="flex-row items-center gap-2 bg-sheet-solid px-5">
                <AppText accessibilityRole="header" className="min-w-0 flex-1 font-t3-bold text-lg">
                  {props.title}
                </AppText>
                <Button
                  label={gt`Close`}
                  disabled={props.dismissDisabled || !open}
                  onPress={props.onAndroidCloseRequest}
                />
              </View>
            </SafeAreaView>
            {content}
          </SafeAreaProvider>
        ) : (
          <ScreenStack style={{ flex: 1 }}>
            <NativeScreen
              activityState={2}
              enabled
              isNativeStack
              screenId={`app-sheet-${screenId}`}
              scrollEdgeEffects={HEADER_SCROLL_EDGE_EFFECTS}
              className="flex-1 bg-sheet"
            >
              {showSheetRail ? (
                <View collapsable={false} style={{ flex: 1, marginRight: railInset }}>
                  {content}
                </View>
              ) : (
                content
              )}
              <NativeHeader
                backgroundColor="rgba(0,0,0,0)"
                tintColorClassName="accent-foreground"
                hideBackButton
                hideShadow={false}
                title={props.title}
                titleColorClassName="accent-foreground"
                titleFontSize={18}
                titleFontWeight="800"
                translucent
                headerRightBarButtonItems={
                  showSheetRail
                    ? []
                    : [
                        {
                          type: "button",
                          icon: { name: "xmark", type: "sfSymbol" },
                          accessibilityLabel: gt`Close ${{ title: props.title }}`,
                          identifier: `app-sheet-close-${screenId}`,
                          disabled: props.dismissDisabled || (duoRail && !open),
                          onPress: duoRail ? (props.onDuoHeaderCloseRequest ?? close) : close,
                        },
                      ]
                }
              />
            </NativeScreen>
          </ScreenStack>
        )}
        {/* Outside the ScreenStack, which holds screens only. */}
        {showSheetRail ? (
          <DuoEdgeRail testID="sheet-duo-rail" bounds={sheetBounds ?? undefined}>
            <DuoEdgeRailButton
              label={gt`Close ${{ title: props.title }}`}
              icon="xmark"
              disabled={props.dismissDisabled}
              onPress={close}
            />
          </DuoEdgeRail>
        ) : null}
      </View>
    </FormSheet>
  );
}
