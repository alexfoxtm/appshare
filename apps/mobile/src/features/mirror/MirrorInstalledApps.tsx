/**
 * The window chooser's installed-app section. The header asks the Mac for the
 * installed catalog only when it is pressed; a row opens that app without
 * starting a stream. Every ask names the Mac's opaque ids only.
 */

import { Image } from "expo-image";
import { useGT } from "gt-react-native";
import { useRef, useState } from "react";
import { ActivityIndicator, Pressable, View } from "react-native";

import { AppText } from "../../components/ui/AppText";
import { SymbolView } from "../../components/ui/AppSymbol";
import {
  getAppShareMirror,
  isInstalledAppsAvailable,
  type InstalledApp,
  type InstalledAppOpenResult,
} from "../../../modules/appshare-mirror/src/index.ts";
import { WINDOW_CHOOSER_GAP, WINDOW_CHOOSER_STACK_FONT_SCALE } from "./mirrorWindowFilter.ts";
import { MirrorRegion } from "../layout/MirrorRegion";

type CatalogPhase = "idle" | "loading" | "ready" | "empty" | "failed";

type OpenNote = {
  readonly choiceId: string;
  readonly result: InstalledAppOpenResult;
};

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
}) {
  const gt = useGT();
  const [phase, setPhase] = useState<CatalogPhase>("idle");
  const [apps, setApps] = useState<readonly InstalledApp[]>([]);
  const [openingId, setOpeningId] = useState<string | null>(null);
  const [note, setNote] = useState<OpenNote | null>(null);
  // Synchronous guards: two presses in one frame must not send two asks.
  const askingRef = useRef(false);
  const openingRef = useRef(false);

  // An empty or failed answer keeps the section mounted: the header is the
  // only way to ask again, so it must not disappear with the rows.
  if (props.hidden || props.offerId === null || !isInstalledAppsAvailable()) {
    return null;
  }

  const offerId = props.offerId;
  const stacked = props.fontScale >= WINDOW_CHOOSER_STACK_FONT_SCALE;
  const needle = props.query.trim().toLocaleLowerCase();
  const shown = apps.filter((app) => needle === "" || app.app.toLocaleLowerCase().includes(needle));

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

  return (
    <MirrorRegion region="apps" pointerEvents="auto" style={{ gap: 8 }}>
      <Pressable
        accessibilityRole="button"
        accessibilityLabel={gt`Open an app`}
        accessibilityState={{ disabled: phase === "loading" || openingId !== null }}
        className="min-h-[48px] flex-row items-center gap-2 px-1"
        disabled={phase === "loading" || openingId !== null}
        onPress={askCatalog}
      >
        <AppText className="text-base font-t3-medium text-white">{gt`Open an app`}</AppText>
        {phase === "loading" ? <ActivityIndicator color="white" /> : null}
      </Pressable>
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
                <View
                  accessibilityElementsHidden
                  importantForAccessibility="no-hide-descendants"
                  className="size-10 items-center justify-center rounded-xl bg-foreground/10"
                >
                  {app.icon === undefined ? (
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
                      source={{ uri: app.icon }}
                      style={{ width: 40, height: 40 }}
                    />
                  )}
                </View>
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
        <AppText accessibilityLiveRegion="polite" className="px-1 text-sm text-white/70">
          {noteText}
        </AppText>
      )}
    </MirrorRegion>
  );
}
