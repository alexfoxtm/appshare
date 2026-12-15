import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import { createAppLoader, LaunchRoot, type AppLoader } from "./launch";

const splash = vi.hoisted(() => ({ hide: vi.fn(async () => {}) }));

vi.mock("expo-splash-screen", () => ({ hideAsync: splash.hide }));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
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
    useColorScheme: () => "light",
    StyleSheet: { create: <T,>(styles: T) => styles },
  };
});

function RecoveredApp() {
  return <div>recovered app</div>;
}

async function renderLaunch(loader: AppLoader) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<LaunchRoot loader={loader} />);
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

it("dismisses the splash, shows the error and reloads on retry", async () => {
  using _errors = vi.spyOn(console, "error").mockImplementation(() => {});
  let attempts = 0;
  const loader = createAppLoader(() => {
    attempts += 1;
    if (attempts === 1) throw new Error("bundle failed");
    return RecoveredApp;
  });

  await using screen = await renderLaunch(loader);
  expect(screen.text()).toContain("The app couldn't start");
  expect(screen.text()).toContain("bundle failed");
  expect(splash.hide).toHaveBeenCalled();
  expect(attempts).toBe(1);

  await screen.press("Try again");
  expect(screen.text()).toContain("recovered app");
  expect(attempts).toBe(2);
});
