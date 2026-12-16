import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";
import type { EnvironmentConnectionPresentation } from "@t3tools/client-runtime/connection";

import { EnvironmentConnectionNotice } from "./EnvironmentConnectionNotice";

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    View: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("div", null, props.children),
    ActivityIndicator: (props: { readonly accessibilityLabel?: string }) =>
      React.createElement("div", { "aria-label": props.accessibilityLabel }),
  };
});

vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: {
      readonly children?: React.ReactNode;
      readonly accessibilityRole?: string;
      readonly accessibilityLiveRegion?: string;
    }) =>
      React.createElement(
        "span",
        { role: props.accessibilityRole, "aria-live": props.accessibilityLiveRegion },
        props.children,
      ),
  };
});

vi.mock("../../components/ui/Button", async () => {
  const React = await import("react");
  return {
    Button: (props: { readonly label: string; readonly onPress: () => void }) =>
      React.createElement("button", { onClick: props.onPress }, props.label),
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("./ConnectionTraceId", () => ({ ConnectionTraceId: () => null }));

function setup(connection: EnvironmentConnectionPresentation) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const onRetry = vi.fn();
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() =>
    root.render(
      <EnvironmentConnectionNotice
        environmentLabel="Mac Studio"
        connection={connection}
        resource="terminal"
        onRetry={onRetry}
      />,
    ),
  );
  return {
    container,
    onRetry,
    text: () => container.textContent ?? "",
    button: (label: string) =>
      [...container.querySelectorAll("button")].find(
        (candidate) => candidate.textContent === label,
      ) ?? null,
    title: () => container.querySelector("[role='header']"),
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

const base = { error: null, traceId: null } as const;

it("names the offline state and offers no retry the app cannot make", () => {
  using notice = setup({ ...base, phase: "offline" });
  expect(notice.text()).toContain("You are offline");
  expect(notice.text()).toContain("Check your internet connection, then try again.");
  expect(notice.container.querySelector("button")).toBeNull();
  expect(notice.title()?.getAttribute("aria-live")).toBe("polite");
});

it("never promises an automatic retry while the native owner reconnects", () => {
  using notice = setup({ ...base, phase: "reconnecting", error: "Connection refused" });
  expect(notice.text()).toContain("Reconnecting to Mac Studio...");
  expect(notice.text()).toContain("Connection refused");
  expect(notice.text()).not.toContain("automatically");
  // Native owns the retry: no competing manual action.
  expect(notice.container.querySelector("button")).toBeNull();
});

it("keeps the approval instruction without a retry while approval is pending", () => {
  using notice = setup({
    ...base,
    phase: "reconnecting",
    awaitingApproval: true,
    error: "Approve this device with code 123456",
  });
  expect(notice.text()).toContain("Waiting for Mac Studio to approve this device");
  expect(notice.text()).toContain("Approve this device with code 123456");
  expect(notice.container.querySelector("button")).toBeNull();
});

it("offers the one retry when the connection is blocked", () => {
  using notice = setup({ ...base, phase: "error", error: "Host unreachable" });
  expect(notice.text()).toContain("Mac Studio is unavailable");
  expect(notice.text()).toContain("Host unreachable");
  notice.button("Retry now")?.click();
  expect(notice.onRetry).toHaveBeenCalledOnce();
});

it("does not offer a retry for an unsupported client", () => {
  using notice = setup({ ...base, phase: "unsupported" });
  expect(notice.text()).toContain("Client not supported");
  expect(notice.text()).toContain("Use compatible versions of the app and server to connect.");
  expect(notice.container.querySelector("button")).toBeNull();
});
