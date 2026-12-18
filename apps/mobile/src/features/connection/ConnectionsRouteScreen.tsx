import { useGT } from "gt-react-native";

import { useIsFocused, useNavigation, type RouteProp } from "@react-navigation/native";
import type { EnvironmentId } from "@t3tools/contracts";
import { AsyncResult } from "effect/reactivity";
import { Fragment, use, useEffect, useLayoutEffect, useReducer, useRef, useState } from "react";
import {
  Platform,
  Pressable,
  TextInput,
  type TextInputInstance,
  useWindowDimensions,
  View,
} from "react-native";
import { useKeyboardState } from "react-native-keyboard-controller";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import Svg, { Circle, Path } from "react-native-svg";

import type { RootStackParamList } from "../../Stack";
import { SymbolView } from "../../components/ui/AppSymbol";
import { AppText as Text } from "../../components/ui/AppText";
import { useDuoEdgeRail, useDuoEdgeRailInset } from "../../components/ui/DuoEdgeRail";
import { Menu } from "../../components/ui/Menu";
import { home } from "../../connection/homePairing";
import { canScanPairingCode } from "../../connection/pairing-command";
import { useRemoteConnections } from "../../state/use-remote-environment-registry";
import {
  LabelledHomeTabContext,
  useHomeTab,
  useHomeTabsHosted,
} from "../navigation/HomeTabsContext";
import { useNavigationContentClearance } from "../navigation/useNavigationContentClearance";
import { useAppearancePreferences } from "../settings/appearance/AppearancePreferencesProvider";
import { ConnectionScrollView } from "./ConnectionScrollView";
import { ConnectionsDuoRail } from "./ConnectionsDuoRail";
import { ConnectionsTabBar, type ConnectionsTab } from "./DeviceNavigation";
import { type DraftUrls, LocalEnvironmentList } from "./LocalEnvironmentList";
import { LinkedEnvironmentsSection } from "./LinkedEnvironmentsSection";
import { LinkSeveralEnvironmentsAction } from "./LinkSeveralEnvironments";
import { PairEnvironmentSheet, PairingUnavailable } from "./PairEnvironmentSheet";
import { SavedMacMirrorSection } from "./SavedMacMirrorSection";
import { useDevicePreferences } from "./useDevicePreferences";

const HEADER_HORIZONTAL_PADDING = 16;
const HEADER_ICON_SIZE = 48;
// The full row (appearance, title, layout, network, Add Mac and search) leaves the
// title only its flex leftover: at 417 pt that is ~89 pt, less than "Favorites"
// needs, so it wraps. Below 440 the two secondary controls fold into the menu.
const COMPACT_HEADER_WIDTH = 440;
const AMBER = "#805200";

type PinIntent = { readonly environmentId: EnvironmentId; readonly pinned: boolean };

function withoutDraft(drafts: DraftUrls, environmentId: EnvironmentId) {
  if (!(environmentId in drafts)) return drafts;
  const next = { ...drafts };
  delete next[environmentId];
  return next;
}

function PersonGlyph() {
  return (
    <Svg width={18} height={18} viewBox="0 0 24 24">
      <Circle cx={12} cy={8} r={4} fill="#ffffff" />
      <Path d="M4 21a8 8 0 0 1 16 0z" fill="#ffffff" />
    </Svg>
  );
}

export function ConnectionsRouteScreen({
  route,
}: {
  readonly route: RouteProp<RootStackParamList, "Connections">;
}) {
  const [draftUrls, setDraftUrls] = useState<DraftUrls>({});
  const [tab, setTab] = useHomeTab();
  const navigationClearance = useNavigationContentClearance();
  const [query, setQuery] = useState("");
  const [searchOpen, setSearchOpen] = useState(false);
  // The field can commit its last IME composition after blur or Close already
  // cleared the search; that late text must not filter a hidden list.
  const searchOpenRef = useRef(false);
  const gt = useGT();
  const tabTitle =
    tab === "favorites" ? gt`Favorites` : tab === "windows" ? gt`Windows` : gt`Devices`;
  const { themeAppearance } = useAppearancePreferences();
  const dark = themeAppearance === "dark";
  const { layout, toggleLayout, favorites, toggleFavorite, reconcileFavorites } =
    useDevicePreferences();
  const {
    connectedEnvironments,
    onReconnectEnvironment,
    onRemoveEnvironmentPress,
    onSetEnvironmentEnabled,
    onSetEnvironmentPinned,
    onUpdateEnvironment,
  } = useRemoteConnections((environmentId) => {
    // A newer edit can have the same text, even after re-adding the same peer.
    const removedDraft = draftUrls[environmentId];
    setDraftUrls((prev) =>
      removedDraft && prev[environmentId] === removedDraft
        ? withoutDraft(prev, environmentId)
        : prev,
    );
  });
  const pinnedEnvironments = connectedEnvironments.filter((environment) => environment.isPinned);
  const unpinnedEnvironments = connectedEnvironments.filter((environment) => !environment.isPinned);
  const navigation = useNavigation();
  const insets = useSafeAreaInsets();
  const duoRail = useDuoEdgeRail();
  const { width: windowWidth } = useWindowDimensions();
  const narrow = windowWidth - insets.left - insets.right < COMPACT_HEADER_WIDTH;
  const compactPad = Platform.OS === "ios" && Platform.isPad && !duoRail && narrow;
  const labelledTab = use(LabelledHomeTabContext);
  const [expandedId, setExpandedId] = useState<EnvironmentId | null>(null);
  const [pairingOpen, setPairingOpen] = useState(false);
  const keyboardHeight = useKeyboardState((state) => (state.isVisible ? state.height : 0));
  // The rail and the content resolve the same viewport: while the search field
  // owns the keyboard, both reserve for it.
  const railInset = useDuoEdgeRailInset(undefined, searchOpen && !pairingOpen ? keyboardHeight : 0);
  const searchInput = useRef<TextInputInstance>(null);
  const pinIntent = useRef<PinIntent | null>(null);
  const [pinFailure, setPinFailure] = useState<PinIntent | null>(null);
  const focused = useIsFocused();
  const [savedMacsVersion, refreshSavedMacs] = useReducer((version: number) => version + 1, 0);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- retire the sheet and saved read even when blur and refocus are batched
  useLayoutEffect(() => {
    const unsubscribe = navigation.addListener("blur", () => {
      pinIntent.current = null;
      setPinFailure(null);
      setPairingOpen(false);
      searchOpenRef.current = false;
      setSearchOpen(false);
      setQuery("");
      refreshSavedMacs();
    });
    return () => {
      pinIntent.current = null;
      unsubscribe();
    };
  }, [navigation]);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- a removed or moved row no longer owns the pending result
  useLayoutEffect(() => {
    const intent = pinIntent.current;
    if (!intent) return;
    const row = connectedEnvironments.find((item) => item.environmentId === intent.environmentId);
    if (!row || row.isPinned === intent.pinned) {
      pinIntent.current = null;
      setPinFailure(null);
    }
  }, [connectedEnvironments]);
  const handleSetPinned = async (environmentId: EnvironmentId, pinned: boolean) => {
    const intent = { environmentId, pinned };
    pinIntent.current = navigation.isFocused() ? intent : null;
    setPinFailure(null);
    const result = await onSetEnvironmentPinned(environmentId, pinned);
    if (pinIntent.current === intent && navigation.isFocused() && AsyncResult.isFailure(result)) {
      setPinFailure(intent);
    }
  };
  const local = home.isHomePairingAvailable();
  const offerPairing = local || canScanPairingCode();
  const openPairing = () => {
    if (!navigation.isFocused() || !offerPairing) return;
    // The sheet owns the foreground: keep the query, give up the keyboard.
    if (duoRail && searchOpen) searchInput.current?.blur();
    setPairingOpen(true);
  };
  // The root compose button asks this route to open pairing. Consume the
  // request once focused so returning to the tab never reopens the sheet.
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- consumes a one-shot navigation request into this route's sheet state
  useEffect(() => {
    if (route.params?.compose === undefined || !focused) return;
    navigation.setParams({ compose: undefined });
    if (!offerPairing) return;
    if (duoRail && searchOpen) searchInput.current?.blur();
    // oxlint-disable-next-line react/set-state-in-effect -- opening the sheet is the response to the consumed request
    setPairingOpen(true);
  }, [route.params?.compose, focused, offerPairing, navigation, duoRail, searchOpen]);
  const hostedRootNavigation = useHomeTabsHosted() && Platform.OS === "android";
  // The hosted root already has a compose FAB on its navigation surface, so the
  // screen keeps no second Add Mac in the header.
  const showInlinePairing = offerPairing && !hostedRootNavigation;
  // Invalidate pending saves at the event, even if React batches a collapse and reopen.
  const editorRevision = useRef(0);
  const getEditorRevision = () => editorRevision.current;
  const handleToggle = (environmentId: EnvironmentId) => {
    editorRevision.current++;
    setExpandedId((prev) => (prev === environmentId ? null : environmentId));
  };
  const handleDraftUrlChange = (environmentId: EnvironmentId, nextUrl: string | undefined) => {
    editorRevision.current++;
    setDraftUrls((prev) =>
      nextUrl === undefined
        ? withoutDraft(prev, environmentId)
        : { ...prev, [environmentId]: { url: nextUrl } },
    );
  };
  const selectTab = (next: ConnectionsTab) => {
    setTab(next);
  };
  const toggleSearch = () => {
    if (searchOpen) {
      searchOpenRef.current = false;
      setSearchOpen(false);
      setQuery("");
      return;
    }
    searchOpenRef.current = true;
    setSearchOpen(true);
  };
  const trimmedQuery = query.trim().toLocaleLowerCase();
  const matchesQuery = (name: string) =>
    trimmedQuery.length === 0 || name.toLocaleLowerCase().includes(trimmedQuery);
  const filteredPinned = pinnedEnvironments.filter((environment) =>
    matchesQuery(environment.environmentLabel),
  );
  const filteredUnpinned = unpinnedEnvironments.filter((environment) =>
    matchesQuery(environment.environmentLabel),
  );
  const filteredConnected = connectedEnvironments.filter((environment) =>
    matchesQuery(environment.environmentLabel),
  );

  const backgroundColor = dark ? "#000000" : "#ffffff";
  const foregroundColor = dark ? "#ffffff" : "#000000";
  const mutedColor = dark ? "rgba(255, 255, 255, 0.55)" : "rgba(0, 0, 0, 0.6)";
  const showHeading = !hostedRootNavigation || labelledTab !== tab;
  const tightHeader = compactPad || (hostedRootNavigation && showHeading && narrow && !duoRail);
  const headerPadding = tightHeader ? 12 : HEADER_HORIZONTAL_PADDING;
  // A phone-width header carries five controls beside the title. Below 440 they
  // take the iPad-compact sizes so the title keeps a readable slot.
  const narrowPhone = narrow && !duoRail && !compactPad;
  const tightTitle = tightHeader || narrowPhone;
  const iconButton = {
    width: compactPad || narrowPhone ? (Platform.OS === "android" ? 48 : 44) : HEADER_ICON_SIZE,
    height: HEADER_ICON_SIZE,
    alignItems: "center" as const,
    justifyContent: "center" as const,
  };
  const layoutLabel = layout === "grid" ? gt`Show list view` : gt`Show grid view`;
  const layoutIcon =
    layout === "grid" ? (hostedRootNavigation ? "list.bullet" : "list.number") : "square.grid.2x2";
  const openNetwork = () => navigation.navigate("SettingsAppShareNetwork");
  const canGoBack = focused && navigation.canGoBack();

  return (
    <View className="flex-1" style={{ backgroundColor }}>
      <View
        style={{
          paddingTop: insets.top + 6,
          paddingLeft: insets.left + headerPadding,
          paddingRight: duoRail ? headerPadding : insets.right + headerPadding,
          marginRight: railInset,
        }}
      >
        {duoRail ? (
          // The Duo keeps only the heading up here: every control is on the rail.
          <Text
            accessibilityRole="header"
            className="font-t3-bold"
            style={{ minHeight: 48, fontSize: 24, lineHeight: 48, color: foregroundColor }}
          >
            {tabTitle}
          </Text>
        ) : (
          <View
            style={{
              minHeight: 48,
              flexDirection: "row",
              alignItems: "center",
              gap: tightHeader ? 8 : narrowPhone ? 4 : 12,
            }}
          >
            {canGoBack ? (
              <Pressable
                accessibilityLabel={gt`Back`}
                accessibilityRole="button"
                hitSlop={compactPad ? 0 : 8}
                onPress={() => navigation.goBack()}
                style={{
                  width: compactPad ? 44 : 36,
                  height: HEADER_ICON_SIZE,
                  justifyContent: "center",
                }}
              >
                <SymbolView name="chevron.left" size={20} tintColor={foregroundColor} />
              </Pressable>
            ) : null}
            {hostedRootNavigation ? null : (
              <Pressable
                accessibilityLabel={gt`Settings`}
                accessibilityRole="button"
                hitSlop={8}
                onPress={() => navigation.navigate("SettingsAppearance")}
                style={{
                  width: 32,
                  height: 32,
                  borderRadius: 16,
                  alignItems: "center",
                  justifyContent: "center",
                  backgroundColor: AMBER,
                }}
              >
                <PersonGlyph />
              </Pressable>
            )}
            {showHeading ? (
              <Text
                accessibilityRole="header"
                className="font-t3-bold"
                numberOfLines={1}
                style={
                  tightTitle
                    ? { flex: 1, fontSize: 20, color: foregroundColor }
                    : { flexShrink: 1, fontSize: 24, color: foregroundColor }
                }
              >
                {tabTitle}
              </Text>
            ) : null}
            {tightTitle ? null : <View style={{ flex: 1 }} />}
            {compactPad ? (
              <Menu
                accessibilityLabel={gt`More actions`}
                accessibilityRole="button"
                accessible
                actions={[
                  {
                    id: "layout",
                    title: layoutLabel,
                    image: layoutIcon,
                  },
                  {
                    id: "network",
                    title: gt`AppShare Network`,
                    image: "point.3.connected.trianglepath.dotted",
                  },
                ]}
                onPressAction={({ nativeEvent }) => {
                  if (nativeEvent.event === "layout") toggleLayout();
                  else if (nativeEvent.event === "network") openNetwork();
                }}
              >
                <View pointerEvents="none" style={iconButton}>
                  <SymbolView name="ellipsis" size={22} tintColor={foregroundColor} />
                </View>
              </Menu>
            ) : (
              <>
                {searchOpen ? null : (
                  <Pressable
                    accessibilityLabel={layoutLabel}
                    accessibilityRole="button"
                    hitSlop={8}
                    onPress={() => toggleLayout()}
                    style={iconButton}
                  >
                    <SymbolView name={layoutIcon} size={20} tintColor={foregroundColor} />
                  </Pressable>
                )}
                <Pressable
                  accessibilityLabel={gt`AppShare Network`}
                  accessibilityRole="button"
                  hitSlop={6}
                  onPress={openNetwork}
                  style={iconButton}
                >
                  <SymbolView
                    name="point.3.connected.trianglepath.dotted"
                    size={22}
                    tintColor={foregroundColor}
                  />
                </Pressable>
              </>
            )}
            {showInlinePairing ? (
              <Pressable
                accessibilityLabel={gt`Add Mac`}
                accessibilityRole="button"
                hitSlop={compactPad ? 0 : 8}
                onPress={openPairing}
                style={iconButton}
              >
                <SymbolView name="plus" size={24} tintColor={foregroundColor} />
              </Pressable>
            ) : null}
            <Pressable
              accessibilityLabel={searchOpen ? gt`Clear search` : gt`Search`}
              accessibilityRole="button"
              hitSlop={compactPad ? 0 : 8}
              onPress={toggleSearch}
              style={iconButton}
            >
              <SymbolView
                name={searchOpen ? "xmark" : "magnifyingglass"}
                size={23}
                tintColor={foregroundColor}
              />
            </Pressable>
          </View>
        )}
        {searchOpen ? (
          <View style={{ marginTop: 2, marginBottom: 6 }}>
            <TextInput
              ref={searchInput}
              accessibilityLabel={gt`Search by name`}
              autoFocus
              keyboardAppearance={dark ? "dark" : "light"}
              onChangeText={(text) => {
                if (!searchOpenRef.current) return;
                setQuery(text);
              }}
              placeholder={gt`Search by name`}
              placeholderTextColor={mutedColor}
              returnKeyType="search"
              style={{
                minHeight: 44,
                borderRadius: 12,
                paddingHorizontal: 14,
                fontSize: 16,
                color: foregroundColor,
                backgroundColor: dark ? "rgba(255, 255, 255, 0.1)" : "rgba(0, 0, 0, 0.05)",
              }}
              value={query}
            />
          </View>
        ) : null}
      </View>
      <ConnectionScrollView
        className="flex-1"
        // The rail reserves the right band once; the scroll view keeps only
        // its left edge and the vertical bars' automatic insets.
        duoRailReserved={duoRail}
        style={duoRail ? { marginRight: railInset } : undefined}
        showsVerticalScrollIndicator={false}
        contentContainerStyle={{
          paddingBottom: 18 + navigationClearance,
          paddingHorizontal: HEADER_HORIZONTAL_PADDING,
          paddingTop: 8,
        }}
      >
        <View collapsable={false} className="gap-5">
          {focused && !pairingOpen ? (
            <SavedMacMirrorSection
              key={savedMacsVersion}
              tab={tab}
              layout={layout}
              query={query}
              favorites={favorites}
              onToggleFavorite={toggleFavorite}
              onReconcileFavorites={reconcileFavorites}
              onClearQuery={() => setQuery("")}
              emptyAction={
                offerPairing ? (
                  <View className="gap-2">
                    <Text className="text-center font-t3-medium text-foreground">
                      {gt`Tap + to add a Mac. Once paired, tap its name to see its screen.`}
                    </Text>
                    <Text className="text-center text-sm leading-5 text-foreground-muted">
                      {local
                        ? gt`On your Mac, open AppShare → Pair Device… No account needed.`
                        : gt`On your Mac, open Settings → AppShare Network → Pair Device…`}
                    </Text>
                    <Text className="text-center text-sm leading-5 text-foreground-muted">
                      {gt`A Mac paired in an older AppShare has to be paired again.`}
                    </Text>
                  </View>
                ) : undefined
              }
            />
          ) : null}
          {tab === "devices" ? (
            <>
              {filteredPinned.length > 0 ? (
                <View collapsable={false} className="gap-3">
                  <View className="px-1">
                    <Text
                      accessibilityRole="header"
                      className="text-sm font-t3-bold uppercase text-foreground-muted"
                    >
                      {gt`Pinned`}
                    </Text>
                  </View>
                  <LocalEnvironmentList
                    environments={filteredPinned}
                    getEditorRevision={getEditorRevision}
                    expandedId={expandedId}
                    draftUrls={draftUrls}
                    onDraftUrlChange={handleDraftUrlChange}
                    onToggle={handleToggle}
                    onReconnect={onReconnectEnvironment}
                    onRemove={onRemoveEnvironmentPress}
                    onSetEnabled={onSetEnvironmentEnabled}
                    onSetPinned={handleSetPinned}
                    pinFailureId={pinFailure?.pinned === false ? pinFailure.environmentId : null}
                    onUpdate={onUpdateEnvironment}
                  />
                </View>
              ) : null}
              {filteredUnpinned.length > 0 ? (
                <View
                  collapsable={false}
                  className={filteredPinned.length > 0 ? "gap-3" : undefined}
                >
                  {filteredPinned.length > 0 ? (
                    <View className="px-1">
                      <Text
                        accessibilityRole="header"
                        className="text-sm font-t3-bold uppercase text-foreground-muted"
                      >
                        {gt`Other environments`}
                      </Text>
                    </View>
                  ) : null}
                  <LocalEnvironmentList
                    environments={filteredUnpinned}
                    getEditorRevision={getEditorRevision}
                    expandedId={expandedId}
                    draftUrls={draftUrls}
                    onDraftUrlChange={handleDraftUrlChange}
                    onToggle={handleToggle}
                    onReconnect={onReconnectEnvironment}
                    onRemove={onRemoveEnvironmentPress}
                    onSetEnabled={onSetEnvironmentEnabled}
                    onSetPinned={handleSetPinned}
                    pinFailureId={pinFailure?.pinned ? pinFailure.environmentId : null}
                    onUpdate={onUpdateEnvironment}
                  />
                </View>
              ) : null}
            </>
          ) : null}
          {offerPairing ? null : (
            <Text className="text-center text-sm leading-5 text-foreground-muted">
              <PairingUnavailable />
            </Text>
          )}
          {tab === "devices"
            ? filteredConnected
                .filter((environment) => environment.connectionState === "connected")
                .map((environment) => (
                  <Fragment key={environment.environmentId}>
                    <LinkedEnvironmentsSection
                      environmentId={environment.environmentId}
                      environmentLabel={environment.environmentLabel}
                    />
                    <LinkSeveralEnvironmentsAction
                      environmentId={environment.environmentId}
                      environmentLabel={environment.environmentLabel}
                    />
                  </Fragment>
                ))
            : null}
        </View>
      </ConnectionScrollView>
      {duoRail ? (
        <ConnectionsDuoRail
          onBack={canGoBack ? () => navigation.goBack() : null}
          tab={tab}
          onChangeTab={selectTab}
          searchOpen={searchOpen && !pairingOpen}
          hidden={pairingOpen}
          onToggleSearch={toggleSearch}
          layout={layout}
          onToggleLayout={() => toggleLayout()}
          onAddMac={offerPairing ? openPairing : null}
          onNetwork={() => navigation.navigate("SettingsAppShareNetwork")}
          onAppearance={() => navigation.navigate("SettingsAppearance")}
          appearanceGlyph={
            <View
              style={{
                width: 32,
                height: 32,
                borderRadius: 16,
                alignItems: "center",
                justifyContent: "center",
                backgroundColor: AMBER,
              }}
            >
              <PersonGlyph />
            </View>
          }
        />
      ) : hostedRootNavigation ? null : (
        <ConnectionsTabBar
          bottomInset={insets.bottom}
          dark={dark}
          leftInset={insets.left}
          onChange={selectTab}
          rightInset={insets.right}
          tab={tab}
        />
      )}
      {focused && pairingOpen ? (
        <PairEnvironmentSheet
          inline={duoRail}
          onSaved={() => {
            // The Mac is already saved: show it now, so it can be opened
            // without leaving the screen or waiting for the sheet to close.
            refreshSavedMacs();
            if (searchOpen) toggleSearch();
            selectTab("devices");
          }}
          onDevicesMayHaveChanged={refreshSavedMacs}
          onClose={() => {
            setPairingOpen(false);
            refreshSavedMacs();
          }}
        />
      ) : null}
    </View>
  );
}
