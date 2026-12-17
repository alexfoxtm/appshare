import Constants from "expo-constants";
import { requireOptionalNativeModule } from "expo";

import { isObserveConfigured } from "../../../plugins/lib/observeConfig.cjs";

// expo-observe requires its native module and installs a global error handler on import.
// Android drops the module from autolinking without a valid EAS project ID; checking the
// module on both platforms keeps one rule instead of a per-platform special case.
const Observe = requireOptionalNativeModule("ExpoObserve")
  ? (require("expo-observe") as typeof import("expo-observe")).Observe
  : null;
const appVariant: unknown = Constants.expoConfig?.extra?.appVariant;

// The native module builds its dispatch endpoints from extra.eas.projectId, so a relay
// alone must not advertise reporting that could never send.
export const crashReportingAvailable =
  Observe !== null && isObserveConfigured(Constants.expoConfig?.extra);

interface PromiseRejectionTracker {
  readonly enablePromiseRejectionTracker?: (options: {
    readonly allRejections: boolean;
    readonly onUnhandled: (id: number, rejection: unknown) => void;
  }) => void;
}

// React Native tracks unhandled rejections only in development, for LogBox; Observe has no hook.
if (Observe && !__DEV__) {
  const hermes: PromiseRejectionTracker | undefined = Reflect.get(globalThis, "HermesInternal");
  hermes?.enablePromiseRejectionTracker?.({
    allRejections: true,
    onUnhandled: (_id, rejection) => Observe.reportError(rejection),
  });
}

let latestConfiguration = 0;
let reportsEnabled = false;

/** The dispatch state Observe was last configured with, for the observability report. */
export const crashReportsEnabled = () => reportsEnabled;

// While sending is off, a dispatch pass drops what it finds, so one runs before turning it back on.
// Best effort: Observe skips the pass while it is backing off from a failed send.
export async function setCrashReportsEnabled(enabled: boolean) {
  if (!Observe) return;
  const configuration = ++latestConfiguration;
  const dispatchingEnabled = crashReportingAvailable && enabled;
  reportsEnabled = dispatchingEnabled;
  if (dispatchingEnabled) {
    await Observe.dispatchEvents();
    if (configuration !== latestConfiguration) return;
  }
  Observe.configure({
    dispatchingEnabled,
    ...(typeof appVariant === "string" ? { environment: appVariant } : {}),
  });
}

if (!crashReportingAvailable) {
  void setCrashReportsEnabled(false);
} else {
  // Observe keeps its last configuration across launches; configuring it off while the setting
  // loads would drop the last session's native crash. Imported lazily so the persistence graph
  // never runs ahead of the imports `index.ts` orders first.
  const changedSinceLoad = () => latestConfiguration !== 0;
  void import("../../persistence/imperative")
    .then(({ loadPreferences }) => loadPreferences())
    .then(
      (preferences) =>
        changedSinceLoad()
          ? undefined
          : setCrashReportsEnabled(preferences.crashReportsEnabled !== false),
      // Observe keeps the last choice it was given, which stands in for the unreadable one.
      (error: unknown) => console.warn("[observe] could not read the crash report setting", error),
    )
    .catch((error: unknown) => {
      console.warn("[observe] could not apply the crash report setting", error);
    });
}
