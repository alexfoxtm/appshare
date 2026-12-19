/**
 * The window chooser's installed-app section. The header asks the Mac for the
 * installed catalog only when it is pressed; a row opens that app without
 * starting a stream. Every ask names the Mac's opaque ids only.
 */

import { Image } from "expo-image";
import { useGT } from "gt-react-native";
import { useEffect, useRef, useState } from "react";
import { ActivityIndicator, Platform, Pressable, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import { ListSection } from "../../components/ui/ListSection";
import { RowPressable } from "../../components/ui/RowPressable";
import { cn } from "../../lib/cn";
import {
  getAppShareMirror,
  isInstalledAppsAvailable,
  type InstalledApp,
  type InstalledAppOpenResult,
} from "../../../modules/appshare-mirror/src/index.ts";
import { WINDOW_CHOOSER_GAP, WINDOW_CHOOSER_STACK_FONT_SCALE } from "./mirrorWindowFilter.ts";
import { MIRROR_CHROME_BODY, MIRROR_CHROME_TITLE } from "./mirrorChromeTokens.ts";
import { MirrorRegion } from "../layout/MirrorRegion";

type CatalogPhase = "idle" | "loading" | "ready" | "empty" | "failed";

type OpenNote = {
  readonly choiceId: string;
  readonly result: InstalledAppOpenResult;
};

/** One grouped list row's text inset, matching the native list's leading rail. */
const LIST_INSET = 16;

const android = Platform.OS === "android";

/** The section note: the Material muted role on Android, the fixed Neon pair on iOS. */
const NOTE_TEXT = android ? "text-foreground-muted" : undefined;
const NOTE_STYLE = android ? undefined : { color: MIRROR_CHROME_BODY };

/** The app mark: the catalog icon when the Mac sent one, else the grid symbol. */
function InstalledAppIcon(props: { readonly app: InstalledApp }) {
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      className="size-10 items-center justify-center rounded-xl bg-foreground/10"
    >
      {props.app.icon === undefined ? (
        <SymbolView
          name="square.grid.2x2"
          size={22}
          tintColorClassName="accent-secondary-foreground"
        />
      ) : (
        <Image
          accessibilityIgnoresInvertColors
          // Catalog icons stay in memory for the live offer only.
          cachePolicy="none"
          contentFit="contain"
          source={{ uri: props.app.icon }}
          style={{ width: 40, height: 40 }}
        />
      )}
    </View>
  );
}

/**
 * One installed app with no window in this offer. It is not a window: it has no
 * still, no count and no app chip, and it never takes input.
 */
export function MirrorInstalledApps(props: {
  /** The live exact offer; null once picked or gone, which hides the section. */
  readonly offerId: string | null;
  readonly query: string;
  readonly fontScale: number;
  readonly rowWidth: number;
  /** A chip is a window filter, so an app with a chip has no installed row. */
  readonly hidden: boolean;
  /**
   * The note and one list refresh after an app opened (or was already open),
   * so its window can appear. The chooser shows the note: this section is
   * remounted by the refresh it starts.
   */
  readonly onOpened: (note: string) => void;
  /** Bumped by the chooser's empty-state CTA to ask the catalog without a header press. */
  readonly openSignal?: number;
  /** The signal was consumed, so a remount never repeats the same ask. */
  readonly onOpenHandled?: () => void;
  /** Whether this section draws its own Open an app header. */
  readonly showHeader?: boolean;
}) {
  const gt = useGT();
  const [phase, setPhase] = useState<CatalogPhase>("idle");
  const [apps, setApps] = useState<readonly InstalledApp[]>([]);
  const [openingId, setOpeningId] = useState<string | null>(null);
  const [note, setNote] = useState<OpenNote | null>(null);
  // Synchronous guards: two presses in one frame must not send two asks.
  const askingRef = useRef(false);
  const openingRef = useRef(false);

  const offerId = props.offerId;

  const askCatalog = () => {
    if (askingRef.current || openingRef.current || offerId === null) return;
    const ask = getAppShareMirror().requestInstalledApps;
    if (ask === undefined) return;
    askingRef.current = true;
    setPhase("loading");
    void ask({ offerId })
      .then((list) => {
        setApps(list);
        setPhase(list.length === 0 ? "empty" : "ready");
      })
      .catch(() => setPhase("failed"))
      .finally(() => {
        askingRef.current = false;
      });
  };

  // The chooser's empty state asks for the catalog through this signal; the
  // last one handled is kept so a re-render never repeats the ask.
  const handledSignal = useRef(0);
  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- follows a press outside this section
  useEffect(() => {
    const signal = props.openSignal ?? 0;
    if (signal === 0 || signal === handledSignal.current) return;
    handledSignal.current = signal;
    askCatalog();
    props.onOpenHandled?.();
  });

  // An empty or failed answer keeps the section mounted: the header is the
  // only way to ask again, so it must not disappear with the rows.
  if (props.hidden || offerId === null || !isInstalledAppsAvailable()) {
    return null;
  }

  const stacked = props.fontScale >= WINDOW_CHOOSER_STACK_FONT_SCALE;
  const needle = props.query.trim().toLocaleLowerCase();
  const shown = apps.filter((app) => needle === "" || app.app.toLocaleLowerCase().includes(needle));

  const noteFor = (app: InstalledApp, result: InstalledAppOpenResult): string =>
    result.note?.trim()
      ? result.note.trim()
      : result.outcome === "alreadyOpen"
        ? gt`Already open on your Mac.`
        : result.outcome === "couldNotOpen"
          ? gt`Couldn’t open ${app.app}.`
          : gt`Opened on your Mac.`;

  const openApp = (app: InstalledApp) => {
    if (openingRef.current || offerId === null) return;
    const open = getAppShareMirror().openInstalledApp;
    if (open === undefined) return;
    openingRef.current = true;
    setOpeningId(app.id);
    setNote(null);
    void open({ offerId, choiceId: app.id })
      .then((result) => {
        setNote({ choiceId: app.id, result });
        // The chooser's list is frozen: an app that opened, or was already
        // open, only shows its window after one refresh. A refusal does not.
        if (result.outcome !== "couldNotOpen") props.onOpened(noteFor(app, result));
      })
      .catch(() => setNote({ choiceId: app.id, result: { outcome: "couldNotOpen" } }))
      .finally(() => {
        openingRef.current = false;
        setOpeningId(null);
      });
  };

  const notedApp = note === null ? undefined : apps.find((app) => app.id === note.choiceId);
  const noteText = note === null || notedApp === undefined ? null : noteFor(notedApp, note.result);
  const catalogLine =
    phase === "empty"
      ? gt`No apps are available to open on your Mac.`
      : phase === "failed"
        ? gt`Couldn't load the app list. Tap Open an app to try again.`
        : null;

  // Android draws the section as a native grouped list: the ask is a row, and
  // every app is one ripple and one TalkBack stop. iOS keeps the Neon layout.
  if (android) {
    return (
      <MirrorRegion region="apps" pointerEvents="auto" style={{ gap: 8 }}>
        <ListSection>
          {(props.showHeader ?? true) ? (
            <RowPressable
              accessibilityRole="button"
              accessibilityLabel={gt`Open an app`}
              accessibilityState={{
                disabled: phase === "loading" || openingId !== null,
                busy: phase === "loading",
              }}
              disabled={phase === "loading" || openingId !== null}
              onPress={askCatalog}
            >
              <View
                className="min-h-14 flex-row items-center gap-3 pr-4"
                style={{ paddingLeft: LIST_INSET }}
              >
                <SymbolView
                  name="square.grid.2x2"
                  size={24}
                  tintColorClassName="accent-foreground-muted"
                />
                <AppText className="flex-1 text-base font-t3-medium text-foreground">
                  {gt`Open an app`}
                </AppText>
                {phase === "loading" ? <ActivityIndicator /> : null}
              </View>
            </RowPressable>
          ) : null}
          {shown.map((app) => {
            const opening = openingId === app.id;
            return (
              <RowPressable
                key={app.id}
                accessibilityRole="button"
                accessibilityLabel={gt`${app.app}, no open window. Opens on your Mac.`}
                accessibilityState={{ disabled: openingId !== null, busy: opening }}
                disabled={openingId !== null}
                onPress={() => openApp(app)}
                className="border-t border-border-subtle"
              >
                <View
                  className="min-h-14 flex-row items-center gap-3 py-2.5 pr-4"
                  style={{ paddingLeft: LIST_INSET }}
                >
                  <InstalledAppIcon app={app} />
                  <View className="min-w-0 flex-1 gap-0.5">
                    <AppText numberOfLines={2} className="text-base font-t3-medium text-foreground">
                      {app.app}
                    </AppText>
                    <AppText numberOfLines={2} className="text-sm text-foreground-muted">
                      {opening ? gt`Opening…` : gt`No open window`}
                    </AppText>
                  </View>
                </View>
              </RowPressable>
            );
          })}
        </ListSection>
        {catalogLine === null ? null : (
          <AppText
            accessibilityLiveRegion="polite"
            className={cn("px-1 text-sm", NOTE_TEXT)}
            style={NOTE_STYLE}
          >
            {catalogLine}
          </AppText>
        )}
        {noteText === null ? null : (
          <AppText
            accessibilityLiveRegion="polite"
            className={cn("px-1 text-sm", NOTE_TEXT)}
            style={NOTE_STYLE}
          >
            {noteText}
          </AppText>
        )}
      </MirrorRegion>
    );
  }

  return (
    <MirrorRegion region="apps" pointerEvents="auto" style={{ gap: 8 }}>
      {(props.showHeader ?? true) ? (
        <Pressable
          accessibilityRole="button"
          accessibilityLabel={gt`Open an app`}
          accessibilityState={{ disabled: phase === "loading" || openingId !== null }}
          className="min-h-[48px] flex-row items-center gap-2 px-1"
          disabled={phase === "loading" || openingId !== null}
          onPress={askCatalog}
        >
          <AppText className="text-base font-t3-medium" style={{ color: MIRROR_CHROME_TITLE }}>
            {gt`Open an app`}
          </AppText>
          {phase === "loading" ? <ActivityIndicator color={MIRROR_CHROME_TITLE} /> : null}
        </Pressable>
      ) : null}
      {catalogLine === null ? null : (
        <AppText accessibilityLiveRegion="polite" className="px-1 text-sm text-white/70">
          {catalogLine}
        </AppText>
      )}
      {shown.length > 0 ? (
        <View className="flex-row flex-wrap" style={{ gap: WINDOW_CHOOSER_GAP }}>
          {shown.map((app) => {
            const opening = openingId === app.id;
            return (
              <Pressable
                key={app.id}
                accessibilityRole="button"
                accessibilityLabel={gt`${app.app}, no open window. Opens on your Mac.`}
                accessibilityState={{ disabled: openingId !== null, busy: opening }}
                disabled={openingId !== null}
                onPress={() => openApp(app)}
                style={{ width: props.rowWidth, minHeight: 48 }}
                className={
                  stacked
                    ? "gap-2 rounded-2xl bg-secondary px-3 py-3 active:opacity-70"
                    : "flex-row items-center gap-3 rounded-2xl bg-secondary px-3 py-2.5 active:opacity-70"
                }
              >
                <InstalledAppIcon app={app} />
                <View className={stacked ? "gap-0.5" : "flex-1 gap-0.5"}>
                  <AppText
                    numberOfLines={stacked ? 3 : 2}
                    className="text-base font-t3-medium text-secondary-foreground"
                  >
                    {app.app}
                  </AppText>
                  <AppText numberOfLines={2} className="text-sm text-foreground-muted">
                    {opening ? gt`Opening…` : gt`No open window`}
                  </AppText>
                </View>
              </Pressable>
            );
          })}
        </View>
      ) : null}
      {noteText === null ? null : (
        <AppText
          accessibilityLiveRegion="polite"
          className={cn("px-1 text-sm", NOTE_TEXT)}
          style={NOTE_STYLE}
        >
          {noteText}
        </AppText>
      )}
    </MirrorRegion>
  );
}
