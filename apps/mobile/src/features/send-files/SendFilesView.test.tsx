// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import { SendFilesView, type SendFilesViewProps } from "./SendFilesView";

vi.mock("react-native", () => ({
  View: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({ label, tone, onPress }: { label: string; tone: string; onPress: () => void }) => (
    <button type="button" data-tone={tone} onClick={onPress}>
      {label}
    </button>
  ),
}));
vi.mock("../../components/ui/ScreenScrollView", () => ({
  ScreenScrollView: ({ children }: { children: ReactNode }) => <main>{children}</main>,
}));

function mount() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  return {
    container,
    render: (props: SendFilesViewProps) => act(() => root.render(<SendFilesView {...props} />)),
    [Symbol.dispose]() {
      act(() => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

const clearance = { top: 44, bottom: 34, left: 0, right: 0 };
const items = Array.from({ length: 50 }, (_, index) => ({
  id: String(index),
  name: `Image ${index}.jpg`,
  detail: "1 MB",
  action: { label: "Remove", accessibilityLabel: `Remove Image ${index}.jpg`, onPress: vi.fn() },
}));

it("only the current main action fires as the batch changes", () => {
  using ui = mount();
  const run = vi.fn();
  for (const [stateLine, label, other, files] of [
    ["Connecting", "Cancel", null, []],
    ["Not allowed", "Back", null, []],
    ["Locked", "Back", null, []],
    ["Outdated", "Back", null, []],
    ["Close Mirror first", "Back", null, []],
    ["End Terminal first", "Back", null, []],
    ["Unreachable", "Try Again", null, []],
    ["", "Photos", "Files", []],
    ["50 items", "Send", "Add More", items],
    ["Preparing", "Cancel", null, items],
    ["Sending", "Stop", null, items],
    ["Sent", "Done", "Send More", items],
    ["Some failed", "Done", null, items],
    ["Stopped", "Send Remaining", "Done", items],
    [
      "Not confirmed",
      "Done",
      null,
      [
        {
          id: "1",
          name: "clip.mov",
          detail: "Check Studio",
          action: {
            label: "Send Again",
            accessibilityLabel: "Send clip.mov again",
            onPress: vi.fn(),
          },
        },
      ],
    ],
  ] as const) {
    ui.render({
      title: "Send to Studio",
      stateLine,
      ...(label === "Stop" ? { progress: { label: "clip.mov", percent: 48 } } : {}),
      guidance: [],
      clearance,
      items: files,
      primary: { label, onPress: () => run(label) },
      ...(other ? { secondary: { label: other, onPress: vi.fn() } } : {}),
    });
    const buttons = ui.container.querySelectorAll<HTMLButtonElement>('button[data-tone="primary"]');
    expect(buttons).toHaveLength(1);
    buttons.item(0).click();
    expect(run.mock.calls).toEqual([[label]]);
    run.mockClear();
  }
});

it("shows a pick notice under the state line", () => {
  using ui = mount();
  ui.render({
    title: "Send to Studio",
    notice: { text: "3 items couldn't be added", tone: "warning" },
    guidance: [],
    clearance,
    items: [],
    primary: { label: "Send", onPress: vi.fn() },
  });
  expect(ui.container.textContent).toContain("3 items couldn't be added");
});

it("keeps the scrolled list mounted across rotation and unfolding", () => {
  using ui = mount();
  const props = {
    title: "Send to Studio",
    guidance: [],
    clearance,
    items,
    primary: { label: "Send", onPress: vi.fn() },
  };
  ui.render(props);
  const list = ui.container.querySelector("main");
  if (!list) throw new Error("Missing file list");
  list.scrollTop = 720;
  for (const insets of [
    { top: 0, bottom: 16, left: 44, right: 44 },
    { top: 24, bottom: 16, left: 0, right: 0 },
  ]) {
    ui.render({ ...props, clearance: insets });
    expect(ui.container.querySelector("main")?.scrollTop).toBe(720);
  }
});
