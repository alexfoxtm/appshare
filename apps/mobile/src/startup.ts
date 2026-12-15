import * as SplashScreen from "expo-splash-screen";

import { environmentCatalog } from "./connection/catalog";
import {
  disposeOnFoundationReplace,
  type FoundationHotModule,
} from "./lib/foundation-fast-refresh";
import { appAtomRegistry } from "./state/atom-registry";
import { mobilePreferencesAtom } from "./state/preferences";
import { shellCachesReadAtom } from "./state/shell";

declare const module: { readonly hot?: FoundationHotModule } | undefined;

// Bound how long App evaluation waits for the saved catalog and initial native I/O kickoff so a
// locked keychain or slow storage never delays rendering the shell.
const EARLY_STARTUP_CAP_MS = 25;
// Brief yield after catalog hydration so supervisor fibers read credentials and dispatch their
// first native HTTP request before App's module graph occupies the JS thread.
const CONNECTION_KICKOFF_YIELD_MS = 4;

void SplashScreen.preventAutoHideAsync().catch(() => {});

const startupDisposers = [
  // Mounts the connection catalog and fans out to each enabled environment's cached shell
  // and opening-session sync before App's UI module graph evaluates.
  appAtomRegistry.mount(shellCachesReadAtom),
  appAtomRegistry.mount(mobilePreferencesAtom),
];

disposeOnFoundationReplace(typeof module === "undefined" ? undefined : module.hot, () => {
  for (const dispose of startupDisposers) dispose();
});

let earlyStartupReady: Promise<void> | null = null;

/** Drops the retained promise so the next wait runs startup again, after a failed app load. */
export function resetEarlyStartup(): void {
  earlyStartupReady = null;
}

/**
 * Resolves once the connection catalog is hydrated and enabled environments have had a brief
 * window to start native storage and network I/O before App evaluates, or after a short cap so
 * offline or locked launches never stall.
 */
export function waitForEarlyStartup(): Promise<void> {
  earlyStartupReady ??= new Promise<void>((resolve) => {
    let settled = false;
    let unsubCatalog: (() => void) | null = null;
    let capTimer: ReturnType<typeof setTimeout> | null = null;
    let yieldTimer: ReturnType<typeof setTimeout> | null = null;

    const cleanup = () => {
      unsubCatalog?.();
      unsubCatalog = null;
      if (capTimer !== null) {
        clearTimeout(capTimer);
        capTimer = null;
      }
      if (yieldTimer !== null) {
        clearTimeout(yieldTimer);
        yieldTimer = null;
      }
    };

    const done = () => {
      if (settled) return;
      settled = true;
      cleanup();
      resolve();
    };

    const onCatalog = () => {
      if (settled) return;
      const catalog = appAtomRegistry.get(environmentCatalog.catalogValueAtom);
      if (!catalog.isReady) return;
      unsubCatalog?.();
      unsubCatalog = null;
      let hasEnabled = false;
      for (const entry of catalog.entries.values()) {
        if (entry.enabled) {
          hasEnabled = true;
          break;
        }
      }
      if (!hasEnabled) {
        done();
        return;
      }
      yieldTimer = setTimeout(done, CONNECTION_KICKOFF_YIELD_MS);
    };

    capTimer = setTimeout(done, EARLY_STARTUP_CAP_MS);
    unsubCatalog = appAtomRegistry.subscribe(environmentCatalog.catalogValueAtom, onCatalog);
    onCatalog();
  });
  return earlyStartupReady;
}
