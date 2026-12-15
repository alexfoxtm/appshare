import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { createAppLoader, LaunchRoot, type AppLoader } from "./launch";

const mocks = vi.hoisted(() => ({
  hideSplash: vi.fn(async () => {}),
  devReload: vi.fn(),
  updateReload: vi.fn(async () => {}),
  resetEarlyStartup: vi.fn(),
}));

const devMode = vi.hoisted(() => ({ enabled: false }));

// The bundler folds `__DEV__` to a constant before this file runs, so tests switch the
// environment through the module that reads it instead of a global.
vi.mock("./dev-mode", () => ({ isDevelopmentBuild: () => devMode.enabled }));

vi.mock("expo-splash-screen", () => ({ hideAsync: mocks.hideSplash }));
vi.mock("expo-updates", () => ({ reloadAsync: mocks.updateReload }));

vi.mock("react-native-safe-area-context", async () => {
  const React = await import("react");
  return {
    SafeAreaView: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", { "data-safe-area": "true" }, props.children),
  };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    ScrollView: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", { "data-scroll": "true" }, props.children),
    Text: (props: { readonly children?: ReactNode; readonly accessibilityRole?: string }) =>
      React.createElement("span", { role: props.accessibilityRole }, props.children),
    Pressable: (props: {
      readonly children?: ReactNode;
      readonly disabled?: boolean;
      readonly onPress?: () => void;
    }) =>
      React.createElement(
        "button",
        { disabled: props.disabled, onClick: props.onPress },
        props.children,
      ),
    DevSettings: { reload: mocks.devReload },
    useColorScheme: () => "light",
    StyleSheet: { create: <T,>(styles: T) => styles },
  };
});

afterEach(() => {
  devMode.enabled = false;
  vi.clearAllMocks();
});

function RecoveredApp() {
  return <div>recovered app</div>;
}

async function renderLaunch(loader: AppLoader, onRetry?: () => void) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<LaunchRoot loader={loader} onRetry={onRetry} />);
  });
  return {
    container,
    text: () => container.textContent ?? "",
    button: (label: string) =>
      [...container.querySelectorAll("button")].find(
        (candidate) => candidate.textContent === label,
      ) ?? null,
    press: async (label: string) => {
      await act(async () => {
        [...container.querySelectorAll("button")]
          .find((candidate) => candidate.textContent === label)
          ?.click();
      });
    },
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
    },
  };
}

it("forgets a failed load so the next call tries again", async () => {
  let attempts = 0;
  const loader = createAppLoader(() => {
    attempts += 1;
    if (attempts === 1) throw new Error("first load failed");
    return RecoveredApp;
  });

  await expect(loader.load()).rejects.toThrow("first load failed");
  await expect(loader.load()).resolves.toBe(RecoveredApp);
  expect(attempts).toBe(2);
});

it("dismisses the splash and shows fixed copy with only a category in a shipped build", async () => {
  using errors = vi.spyOn(console, "error").mockImplementation(() => {});
  const loader = createAppLoader(() => {
    throw new Error("bundle failed at /Users/alex/secret.ts?token=abc");
  });

  await using screen = await renderLaunch(loader);
  expect(screen.text()).toContain("The app couldn't start");
  expect(screen.text()).toContain(
    "Something went wrong while starting the app. Try again, or close and reopen it.",
  );
  expect(screen.text()).not.toContain("bundle failed");
  expect(screen.text()).not.toContain("secret");
  expect(mocks.hideSplash).toHaveBeenCalled();
  expect(errors.mock.calls).toEqual([["[launch] the app failed to load", "error"]]);
});

it("logs a known error name as its own category", async () => {
  using errors = vi.spyOn(console, "error").mockImplementation(() => {});
  const loader = createAppLoader(() => {
    throw new TypeError("bundle failed");
  });

  await using screen = await renderLaunch(loader);
  expect(screen.text()).toContain("The app couldn't start");
  expect(errors.mock.calls).toEqual([["[launch] the app failed to load", "type-error"]]);
});

it("falls back to the generic category for an unknown error name", async () => {
  using errors = vi.spyOn(console, "error").mockImplementation(() => {});
  const loader = createAppLoader(() => {
    const error = new Error("bundle failed");
    error.name = "SomethingUnexpected";
    throw error;
  });

  await using screen = await renderLaunch(loader);
  expect(screen.text()).toContain("The app couldn't start");
  expect(errors.mock.calls).toEqual([["[launch] the app failed to load", "error"]]);
});

it("does not crash when reading the error name throws", async () => {
  using errors = vi.spyOn(console, "error").mockImplementation(() => {});
  const loader = createAppLoader(() => {
    const error = Object.create(Error.prototype) as Error;
    Object.defineProperty(error, "name", {
      get() {
        throw new Error("the name getter itself failed");
      },
    });
    throw error;
  });

  await using screen = await renderLaunch(loader);
  // The categorization failure stays contained: the recovery screen still renders and the
  // log names the generic category instead of letting a secondary exception escape.
  expect(screen.text()).toContain("The app couldn't start");
  expect(errors.mock.calls).toEqual([["[launch] the app failed to load", "error"]]);
});

it("shows and logs the error details in development", async () => {
  devMode.enabled = true;
  using errors = vi.spyOn(console, "error").mockImplementation(() => {});
  const failure = new Error("bundle failed");
  const loader = createAppLoader(() => {
    throw failure;
  });

  await using screen = await renderLaunch(loader);
  expect(screen.text()).toContain("bundle failed");
  expect(errors.mock.calls).toEqual([["[launch] the app failed to load", "error", failure]]);
});

it("keeps recovery visible when a preloaded app throws on render", async () => {
  using _errors = vi.spyOn(console, "error").mockImplementation(() => {});
  let crashes = 0;
  function CrashingApp(): never {
    crashes += 1;
    throw new Error("warm render exploded");
  }
  const loader = createAppLoader(() => CrashingApp);
  // Warm-start: the entry point preloads the module while the splash is up.
  await loader.load();
  expect(loader.loaded).toBe(CrashingApp);

  await using screen = await renderLaunch(loader);
  expect(screen.text()).toContain("The app couldn't start");
  // The detail is dev-only after the redaction lane; the recovery path is the proof.
  expect(screen.text()).toContain("Something went wrong while starting the app.");
  expect(screen.button("Try again")).not.toBeNull();
  // React re-invokes a throwing child in development while reporting the error, so only
  // committed crash cycles are meaningful: a stale load resolution that remounted the app
  // would crash again and dismiss the splash a second time.
  expect(crashes).toBeGreaterThan(0);
  const settled = crashes;
  await act(async () => {});
  expect(screen.text()).toContain("The app couldn't start");
  expect(crashes).toBe(settled);
  expect(mocks.hideSplash).toHaveBeenCalledOnce();
});

it("shows the recovery UI when the loaded app throws during render", async () => {
  using _errors = vi.spyOn(console, "error").mockImplementation(() => {});
  function CrashingApp(): never {
    throw new Error("render exploded");
  }
  const loader = createAppLoader(() => CrashingApp);

  await using screen = await renderLaunch(loader);
  expect(screen.text()).toContain("The app couldn't start");
  expect(screen.text()).toContain("Something went wrong while starting the app.");
  expect(mocks.hideSplash).toHaveBeenCalled();
  expect(screen.button("Try again")).not.toBeNull();

  await screen.press("Try again");
  expect(mocks.updateReload).toHaveBeenCalledOnce();
});

it("reloads the runtime on retry instead of requiring the failed module again", async () => {
  using _errors = vi.spyOn(console, "error").mockImplementation(() => {});
  let attempts = 0;
  const loader = createAppLoader(() => {
    attempts += 1;
    throw new Error("bundle failed");
  });

  await using screen = await renderLaunch(loader, mocks.resetEarlyStartup);
  await screen.press("Try again");
  expect(mocks.resetEarlyStartup).toHaveBeenCalledOnce();
  expect(mocks.updateReload).toHaveBeenCalledOnce();
  // Metro rethrows the cached evaluation failure, so retry must not go through require again.
  expect(attempts).toBe(1);
});

it("says to reopen the app when a shipped build cannot reload", async () => {
  using errors = vi.spyOn(console, "error").mockImplementation(() => {});
  mocks.updateReload.mockRejectedValueOnce(new Error("updates disabled"));
  const loader = createAppLoader(() => {
    throw new Error("bundle failed");
  });

  await using screen = await renderLaunch(loader);
  await screen.press("Try again");
  expect(mocks.updateReload).toHaveBeenCalledOnce();
  expect(screen.text()).toContain("The app couldn't reload. Close and reopen it to try again.");
  expect(screen.text()).not.toContain("updates disabled");
  expect(screen.button("Try again")).not.toBeNull();
  expect(errors.mock.calls).toEqual([
    ["[launch] the app failed to load", "error"],
    ["[launch] the app failed to reload", "error"],
  ]);
});

it("keeps a very long error message and the retry action reachable", async () => {
  devMode.enabled = true;
  using _errors = vi.spyOn(console, "error").mockImplementation(() => {});
  const longMessage = `bundle failed: ${"the app module could not be evaluated. ".repeat(200)}`;
  const loader = createAppLoader(() => {
    throw new Error(longMessage);
  });

  await using screen = await renderLaunch(loader);
  // The message and the controls share one scrollable container, so neither can be pushed
  // off-screen by a long failure, landscape or large fonts.
  const scroller = screen.container.querySelector('[data-scroll="true"]');
  expect(scroller).not.toBeNull();
  expect(scroller?.textContent).toContain(longMessage);
  expect(scroller?.querySelector("button")?.textContent).toBe("Try again");

  await screen.press("Try again");
  expect(mocks.devReload).toHaveBeenCalledOnce();
});
