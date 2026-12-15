import * as SplashScreen from "expo-splash-screen";
import { Component, createElement, useEffect, useState, type ComponentType, type ReactNode } from "react";
import { Pressable, ScrollView, StyleSheet, Text, useColorScheme } from "react-native";
import { SafeAreaView } from "react-native-safe-area-context";

import { isDevelopmentBuild } from "./dev-mode";
import { reloadApp } from "./reload";

/** The app module, loaded once; a failed attempt is forgotten so the next call retries. */
export interface AppLoader {
  /** The app component once a load has succeeded. */
  readonly loaded: ComponentType | null;
  /** Joins the load in flight, or starts a new one after a failure. */
  load(): Promise<ComponentType>;
}

export function createAppLoader(load: () => ComponentType | Promise<ComponentType>): AppLoader {
  let loaded: ComponentType | null = null;
  let pending: Promise<ComponentType> | null = null;

  function start(): Promise<ComponentType> {
    if (loaded !== null) return Promise.resolve(loaded);
    pending ??= Promise.resolve()
      .then(load)
      .then(
        (app) => {
          loaded = app;
          return app;
        },
        (error: unknown) => {
          // Drop the rejected promise: keeping it would make every retry fail with the same error.
          pending = null;
          throw error;
        },
      );
    return pending;
  }

  return {
    get loaded() {
      return loaded;
    },
    load: start,
  };
}

/**
 * Failure categories are a closed set: shipped logs name one of these instead of the raw
 * exception, which can carry paths, tokens or other user data.
 */
type LaunchFailureCategory =
  | "error"
  | "type-error"
  | "reference-error"
  | "range-error"
  | "syntax-error"
  | "non-error";

const ERROR_NAME_CATEGORIES: ReadonlyMap<string, LaunchFailureCategory> = new Map([
  ["Error", "error"],
  ["TypeError", "type-error"],
  ["ReferenceError", "reference-error"],
  ["RangeError", "range-error"],
  ["SyntaxError", "syntax-error"],
]);

function launchFailureCategory(error: unknown): LaunchFailureCategory {
  try {
    if (!(error instanceof Error)) return "non-error";
    return ERROR_NAME_CATEGORIES.get(error.name) ?? "error";
  } catch {
    // `instanceof` and `.name` can throw (revoked proxies, hostile getters). Reporting a failure
    // must never fail: anything unexpected falls back to the generic category.
    return "error";
  }
}

type LaunchState =
  | { readonly status: "loading" }
  | {
      readonly status: "failed";
      readonly error: unknown;
      readonly retrying: boolean;
      readonly reloadError: unknown;
    }
  | { readonly status: "loaded"; readonly app: ComponentType };

const LOADING_STATE: LaunchState = { status: "loading" };

function loadedState(app: ComponentType): LaunchState {
  return { status: "loaded", app };
}

function failedState(error: unknown): LaunchState {
  return { status: "failed", error, retrying: false, reloadError: null };
}

function reportFailure(phase: "load" | "reload", error: unknown): void {
  const category = launchFailureCategory(error);
  if (isDevelopmentBuild()) {
    console.error(`[launch] the app failed to ${phase}`, category, error);
  } else {
    console.error(`[launch] the app failed to ${phase}`, category);
  }
}

function reportLaunchFailure(error: unknown) {
  reportFailure("load", error);
  // The splash is dismissed inside the loaded app, so a failure must dismiss it here.
  void SplashScreen.hideAsync().catch(() => {});
}

interface RenderCrashBoundaryProps {
  readonly children?: ReactNode;
  readonly onCrash: (error: unknown) => void;
}

interface RenderCrashBoundaryState {
  readonly crashed: boolean;
}

/**
 * Catches render failures in the loaded app so they reach the launch recovery UI.
 * The fallback is intentionally empty: the crash handler moves LaunchRoot into the
 * failed state, which unmounts this boundary and renders the shared recovery screen.
 */
class RenderCrashBoundary extends Component<RenderCrashBoundaryProps, RenderCrashBoundaryState> {
  override state: RenderCrashBoundaryState = { crashed: false };

  static getDerivedStateFromError(): RenderCrashBoundaryState {
    return { crashed: true };
  }

  override componentDidCatch(error: unknown) {
    this.props.onCrash(error);
  }

  override render() {
    return this.state.crashed ? null : this.props.children;
  }
}

/**
 * Renders the app once its module loads, or a recoverable error screen when loading fails.
 * `onRetry` lets the entry point drop startup state before the runtime reloads; this component
 * stays independent of startup so it can render when startup itself failed to evaluate.
 */
export function LaunchRoot(props: { readonly loader: AppLoader; readonly onRetry?: () => void }) {
  const { loader } = props;
  const [state, setState] = useState<LaunchState>(() =>
    loader.loaded === null ? LOADING_STATE : loadedState(loader.loaded),
  );

  // The entry point warms the app module while the splash is up. When it was already
  // warm on mount, the initial state renders it directly and there is nothing to settle:
  // resolving again here could overwrite crash recovery and remount a crashing app.
  // Snapshot at mount: a load that finishes between the first render and this effect
  // still needs settling, so checking inside the effect would hang on the loading screen.
  const [warmedAtMount] = useState(() => loader.loaded !== null);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- the app module loads outside React; this settles its result into the launch UI while mounted
  useEffect(() => {
    if (warmedAtMount) return;
    let active = true;
    loader.load().then(
      (app) => {
        if (active) setState(loadedState(app));
      },
      (error: unknown) => {
        if (!active) return;
        reportLaunchFailure(error);
        setState(failedState(error));
      },
    );
    return () => {
      active = false;
    };
  }, [loader, warmedAtMount]);

  switch (state.status) {
    case "loaded":
      return createElement(
        RenderCrashBoundary,
        {
          onCrash: (error: unknown) => {
            reportLaunchFailure(error);
            setState(failedState(error));
          },
        },
        createElement(state.app),
      );
    case "failed":
      return createElement(LaunchFailure, {
        error: state.error,
        retrying: state.retrying,
        reloadError: state.reloadError,
        onRetry: () => {
          setState((current) =>
            current.status === "failed"
              ? { ...current, retrying: true, reloadError: null }
              : current,
          );
          props.onRetry?.();
          reloadApp().catch((error: unknown) => {
            reportFailure("reload", error);
            setState((current) =>
              current.status === "failed"
                ? { ...current, retrying: false, reloadError: error }
                : current,
            );
          });
        },
      });
    default:
      return null;
  }
}

const LIGHT_COLORS = {
  background: "#ffffff",
  title: "#0a0a0a",
  detail: "#52525b",
  button: "#18181b",
  buttonLabel: "#fafafa",
} as const;

const DARK_COLORS = {
  background: "#0a0a0a",
  title: "#fafafa",
  detail: "#a1a1aa",
  button: "#fafafa",
  buttonLabel: "#0a0a0a",
} as const;

const FAILURE_DESCRIPTION =
  "Something went wrong while starting the app. Try again, or close and reopen it.";

/** Raw exception text is only shown in development builds; shipped builds get fixed copy. */
function failureDetail(error: unknown): string {
  if (!isDevelopmentBuild()) return FAILURE_DESCRIPTION;
  return error instanceof Error ? error.message : String(error);
}

/** Deliberately plain: the app's providers and design system live in the module that failed. */
function LaunchFailure(props: {
  readonly error: unknown;
  readonly retrying: boolean;
  readonly reloadError: unknown;
  readonly onRetry: () => void;
}) {
  const colors = useColorScheme() === "dark" ? DARK_COLORS : LIGHT_COLORS;
  const detail = failureDetail(props.error);
  return (
    <SafeAreaView style={[styles.screen, { backgroundColor: colors.background }]}>
      <ScrollView style={styles.scroll} contentContainerStyle={styles.content}>
        <Text accessibilityRole="header" style={[styles.title, { color: colors.title }]}>
          {/* oxlint-disable-next-line t3code/no-untranslated-copy -- the i18n provider lives in the app that failed to load */}
          The app couldn't start
        </Text>
        <Text style={[styles.detail, { color: colors.detail }]}>{detail}</Text>
        {props.reloadError === null ? null : (
          <Text style={[styles.detail, { color: colors.detail }]}>
            {/* oxlint-disable-next-line t3code/no-untranslated-copy -- the i18n provider lives in the app that failed to load */}
            The app couldn't reload. Close and reopen it to try again.
          </Text>
        )}
        <Pressable
          accessibilityRole="button"
          accessibilityState={{ disabled: props.retrying, busy: props.retrying }}
          disabled={props.retrying}
          onPress={props.onRetry}
          style={({ pressed }) => [
            styles.button,
            { backgroundColor: colors.button, opacity: pressed || props.retrying ? 0.6 : 1 },
          ]}
        >
          <Text style={[styles.buttonLabel, { color: colors.buttonLabel }]}>
            {/* oxlint-disable-next-line t3code/no-untranslated-copy -- the i18n provider lives in the app that failed to load */}
            {props.retrying ? "Restarting…" : "Try again"}
          </Text>
        </Pressable>
      </ScrollView>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  screen: {
    flex: 1,
  },
  scroll: {
    flex: 1,
  },
  content: {
    flexGrow: 1,
    alignItems: "center",
    justifyContent: "center",
    gap: 12,
    padding: 32,
  },
  title: {
    fontSize: 20,
    lineHeight: 26,
    fontWeight: "600",
    textAlign: "center",
  },
  detail: {
    fontSize: 14,
    lineHeight: 20,
    textAlign: "center",
  },
  button: {
    marginTop: 12,
    borderRadius: 999,
    paddingHorizontal: 24,
    paddingVertical: 12,
  },
  buttonLabel: {
    fontSize: 16,
    lineHeight: 20,
    fontWeight: "600",
  },
});
