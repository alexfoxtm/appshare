import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";
import type { EnvironmentId } from "@t3tools/contracts";

import { ConnectionEnvironmentRow } from "./ConnectionEnvironmentRow";
import type { ConnectedEnvironmentSummary } from "../../state/remote-runtime-types";

const harness = vi.hoisted(() => ({
  platform: "ios" as "ios" | "android",
  diagnosis: null as null | { readonly headline: string },
  connectionState: { phase: "offline", attempt: 0 },
  statusText: "Offline",
  freeze: false,
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    AccessibilityInfo: { announceForAccessibility: () => {} },
    Platform: {
      get OS() {
        return harness.platform;
      },
    },
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    Pressable: (props: {
      readonly children?: ReactNode;
      readonly accessibilityLabel?: string;
      readonly accessibilityState?: { readonly expanded?: boolean; readonly disabled?: boolean };
      readonly disabled?: boolean;
      readonly onPress?: () => void;
    }) =>
      React.createElement(
        "button",
        {
          "aria-label": props.accessibilityLabel,
          "aria-expanded": props.accessibilityState?.expanded,
          disabled: props.disabled,
          onClick: props.onPress,
        },
        props.children,
      ),
  };
});

vi.mock("@effect/atom-react", () => ({
  useAtomValue: (atom: unknown) => (atom === "server-config" ? undefined : null),
}));

vi.mock("@t3tools/contracts", () => ({
  resolveEnvironmentMachineKind: () => "mac",
}));

vi.mock("@t3tools/client-runtime/connection", () => ({
  hasSavedBearerRoute: () => false,
  hostFreezeNotice: () =>
    harness.freeze
      ? {
          title: "Mac Studio froze for 5s",
          description: "AppShare on Mac Studio was too busy to answer.",
        }
      : null,
}));

vi.mock("@t3tools/client-runtime/errors", () => ({ errorDisplayMessage: () => null }));

vi.mock("effect/Cause", () => ({ squash: (cause: unknown) => cause }));
vi.mock("effect/reactivity", () => ({ AsyncResult: { isSuccess: () => true } }));

vi.mock("../../i18n/messages", () => ({ m: () => "" }));

vi.mock("../../components/ui/Dialog", () => ({ alert: () => {} }));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});
vi.mock("../../components/EnvironmentMachineSymbol", () => ({
  EnvironmentMachineSymbol: () => null,
}));
vi.mock("../../components/ui/Button", async () => {
  const React = await import("react");
  return {
    Button: (props: { readonly label: string; readonly onPress?: () => void }) =>
      React.createElement("button", { "aria-label": props.label, onClick: props.onPress }),
  };
});
vi.mock("../../components/ui/IconButton", async () => {
  const React = await import("react");
  return {
    IconButton: (props: {
      readonly accessibilityLabel?: string;
      readonly disabled?: boolean;
      readonly onPress?: () => void;
    }) =>
      React.createElement("button", {
        "aria-label": props.accessibilityLabel,
        disabled: props.disabled,
        onClick: props.onPress,
      }),
  };
});
vi.mock("../../components/ui/ThemedSwitch", async () => {
  const React = await import("react");
  return {
    ThemedSwitch: (props: {
      readonly accessibilityLabel?: string;
      readonly value?: boolean;
      readonly onValueChange?: (next: boolean) => void;
    }) =>
      React.createElement(
        "button",
        {
          role: "switch",
          "aria-label": props.accessibilityLabel,
          "aria-checked": props.value,
          onClick: () => props.onValueChange?.(!props.value),
        },
        null,
      ),
  };
});
vi.mock("../../lib/cn", () => ({
  cn: (...values: ReadonlyArray<string | false | null | undefined>) =>
    values.filter(Boolean).join(" "),
}));

vi.mock("../../state/server", () => ({
  serverEnvironment: { configValueAtom: () => "server-config" },
}));
vi.mock("../../state/presentation", () => ({
  environmentPresentations: { presentationAtom: () => "presentation" },
}));

vi.mock("./ConnectionDiagnosisDetails", () => ({
  useConnectionDiagnosis: () => ({
    diagnosis: harness.diagnosis,
    state: harness.connectionState,
  }),
  ConnectionDiagnosisDetails: () => null,
}));
vi.mock("./ConnectionFormField", () => ({ ConnectionFormField: () => null }));
vi.mock("./ConnectionStatusDot", () => ({ ConnectionStatusDot: () => null }));
vi.mock("./ConnectionTraceId", () => ({ ConnectionTraceId: () => null }));
vi.mock("./environmentStatusText", () => ({
  environmentStatusText: () => harness.statusText,
}));

function environment(
  overrides: Partial<ConnectedEnvironmentSummary> = {},
): ConnectedEnvironmentSummary {
  return {
    environmentId: "env-1" as EnvironmentId,
    environmentLabel: "Mac Studio",
    displayUrl: "192.168.1.100:8080",
    isRelayManaged: false,
    isEnabled: true,
    isPinned: false,
    connectionState: "offline",
    connectionError: null,
    connectionErrorTraceId: null,
    ...overrides,
  };
}

function setup(row: ConnectedEnvironmentSummary, expanded = false) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  document.body.appendChild(container);
  const root = createRoot(container);
  act(() =>
    root.render(
      <ConnectionEnvironmentRow
        environment={row}
        expanded={expanded}
        getEditorRevision={() => 0}
        onToggle={() => {}}
        onReconnect={() => {}}
        onRemove={() => {}}
        onSetEnabled={() => {}}
        pinFailed={false}
        onUpdate={async () => ({}) as never}
      />,
    ),
  );
  return {
    container,
    row: () => container.querySelector("button[aria-label]")!,
    button: (label: string) =>
      [...container.querySelectorAll("button")].find(
        (candidate) => candidate.getAttribute("aria-label") === label,
      ) ?? null,
    [Symbol.dispose]: () =>
      act(() => {
        root.unmount();
        container.remove();
      }),
  };
}

it("a switched-off server is announced as Off", () => {
  using ui = setup(environment({ isEnabled: false }));
  expect(ui.row().getAttribute("aria-label")).toContain("Mac Studio");
  // This suite stubs environmentStatusText as "Offline", so a plain substring
  // match would accept it and miss the Off branch disappearing. Match the word.
  expect(ui.row().getAttribute("aria-label")).toMatch(/\bOff\b/);
});

const announcementCases: ReadonlyArray<{
  readonly name: string;
  readonly diagnosis: { readonly headline: string } | null;
  readonly connectionState: { readonly phase: string; readonly attempt: number };
  readonly statusText: string;
  readonly freeze: boolean;
  readonly environment?: Partial<ConnectedEnvironmentSummary>;
  readonly expected: string;
}> = [
  {
    name: "an offline row announces its status",
    diagnosis: null,
    connectionState: { phase: "offline", attempt: 0 },
    statusText: "Offline",
    freeze: false,
    expected: "Expand details for Mac Studio. Offline",
  },
  {
    name: "a diagnosis replaces the status text",
    diagnosis: { headline: "Couldn't reach Mac Studio" },
    connectionState: { phase: "offline", attempt: 0 },
    statusText: "Offline",
    freeze: false,
    expected: "Expand details for Mac Studio. Couldn't reach Mac Studio",
  },
  {
    name: "an offline state does not announce a retry attempt",
    diagnosis: { headline: "Couldn't reach Mac Studio" },
    connectionState: { phase: "offline", attempt: 2 },
    statusText: "Offline",
    freeze: false,
    expected: "Expand details for Mac Studio. Couldn't reach Mac Studio",
  },
  {
    name: "a retry without an attempt is not announced",
    diagnosis: { headline: "Couldn't reach Mac Studio" },
    connectionState: { phase: "reconnecting", attempt: 0 },
    statusText: "Offline",
    freeze: false,
    expected: "Expand details for Mac Studio. Couldn't reach Mac Studio",
  },
  {
    name: "a retry attempt without a diagnosis leaves the status alone",
    diagnosis: null,
    connectionState: { phase: "reconnecting", attempt: 2 },
    statusText: "Reconnecting...",
    freeze: false,
    expected: "Expand details for Mac Studio. Reconnecting...",
  },
  {
    name: "a freeze notice is announced with the status",
    diagnosis: null,
    connectionState: { phase: "offline", attempt: 0 },
    statusText: "Offline",
    freeze: true,
    expected:
      "Expand details for Mac Studio. Offline. Mac Studio froze for 5s. AppShare on Mac Studio was too busy to answer.",
  },
  {
    name: "an empty status falls back to the row action",
    diagnosis: null,
    connectionState: { phase: "offline", attempt: 0 },
    statusText: "",
    freeze: false,
    expected: "Expand details for Mac Studio",
  },
  {
    name: "a switched-off unsupported server announces its status instead of Off",
    diagnosis: null,
    connectionState: { phase: "offline", attempt: 0 },
    statusText: "Client not supported",
    freeze: false,
    environment: { isEnabled: false, connectionState: "unsupported" },
    expected: "Expand details for Mac Studio. Client not supported",
  },
];

it.each(announcementCases)("$name", (testCase) => {
  harness.diagnosis = testCase.diagnosis;
  harness.connectionState = testCase.connectionState;
  harness.statusText = testCase.statusText;
  harness.freeze = testCase.freeze;
  try {
    using ui = setup(environment(testCase.environment));
    expect(ui.row().getAttribute("aria-label")).toBe(testCase.expected);
  } finally {
    harness.diagnosis = null;
    harness.connectionState = { phase: "offline", attempt: 0 };
    harness.statusText = "Offline";
    harness.freeze = false;
  }
});

it("a failing server is announced with its diagnosis, retry attempt and freeze notice", () => {
  harness.diagnosis = { headline: "Couldn't reach Mac Studio" };
  harness.connectionState = { phase: "reconnecting", attempt: 2 };
  harness.freeze = true;
  try {
    using ui = setup(environment({ connectionState: "reconnecting" }));
    const label = ui.row().getAttribute("aria-label")!;
    expect(label).toContain("Couldn't reach Mac Studio");
    expect(label).toContain("Retrying · attempt 2");
    expect(label).toContain("Mac Studio froze for 5s");
    expect(label).toContain("AppShare on Mac Studio was too busy to answer.");
  } finally {
    harness.diagnosis = null;
    harness.connectionState = { phase: "offline", attempt: 0 };
    harness.freeze = false;
  }
});

it("Save, Reconnect and Remove are the same shared controls on both platforms", () => {
  for (const platform of ["ios", "android"] as const) {
    harness.platform = platform;
    const ui = setup(environment(), true);
    try {
      // One Save label, in sentence case, on both platforms.
      expect(ui.button("Save")).not.toBeNull();
      expect(ui.button("SAVE")).toBeNull();
      expect(ui.button("Reconnect Mac Studio")).not.toBeNull();
      expect(ui.button("Remove Mac Studio")).not.toBeNull();
    } finally {
      ui[Symbol.dispose]();
    }
  }
  harness.platform = "ios";
});
