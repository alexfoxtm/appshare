/**
 * The Mirror Spaces row with the payload native really publishes: a lowercase
 * UUID revision, Mission Control's order and canonical decimal UInt64 ids
 * carried as strings. The row appears only for a valid offer, the native
 * capability, an ownership identity and a receiver; a tap hands over exactly
 * what it displayed and only a returned stale shows a note.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import { MirrorSpacesRow } from "./MirrorSpacesRow";
import type { MirrorSpaceAdmission, MirrorSpaceRequest } from "./mirrorSpaces.ts";

/** Exactly the shape `onSourcesChanged` sends: no JS numbers for ids. */
const NATIVE_PAYLOAD = {
  revision: "6f1c2a5e-9b3d-4c8a-8f2e-1d4b6a8c0e2f",
  current: "2",
  ids: ["1", "2", "3"],
  consentSwitch: 1,
} as const;

const OWNERSHIP = "a1b2c3d4-0000-4000-8000-000000000001";

vi.mock("react-native", () => {
  const View = ({ children }: { children?: ReactNode }) => <div>{children}</div>;
  const ScrollView = ({ children, horizontal }: { children?: ReactNode; horizontal?: boolean }) => (
    <div data-scroll={horizontal ? "horizontal" : "vertical"}>{children}</div>
  );
  const ActivityIndicator = () => <span data-switching="true" />;
  return { View, ScrollView, ActivityIndicator, Platform: { OS: "ios" } };
});

vi.mock("../../i18n/messages", () => ({ m: (text: string) => text }));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));

vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));

vi.mock("../../components/ui/RowPressable", () => ({
  RowPressable: ({
    accessibilityLabel,
    accessibilityState,
    children,
    disabled,
    onPress,
  }: {
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean; disabled?: boolean; busy?: boolean };
    children?: ReactNode;
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected}
      disabled={disabled}
      onClick={onPress}
    >
      {children}
    </button>
  ),
}));

vi.mock("../../components/ui/useAndroidControlSizing", () => ({
  useAndroidControlSizing: () => ({ buttonSize: 48 }),
}));

function render(props: Parameters<typeof MirrorSpacesRow>[0]) {
  const host = document.createElement("div");
  document.body.appendChild(host);
  const root = createRoot(host);
  act(() => root.render(<MirrorSpacesRow {...props} />));
  return {
    host,
    text: () => host.textContent ?? "",
    buttons: () => Array.from(host.querySelectorAll("button")),
    press: (label: string) => {
      const button = Array.from(host.querySelectorAll("button")).find(
        (entry) => entry.getAttribute("aria-label") === label,
      );
      if (!button) throw new Error(`no button ${label}`);
      act(() => button.click());
    },
    unmount: () => {
      act(() => root.unmount());
      host.remove();
    },
  };
}

it("shows the row for the real native payload and hands over what it displayed", async () => {
  const requests: MirrorSpaceRequest[] = [];
  const answers: Array<(admission: MirrorSpaceAdmission) => void> = [];
  const ui = render({
    spaces: NATIVE_PAYLOAD,
    canSelect: true,
    ownership: OWNERSHIP,
    onSelect: (request) => {
      requests.push(request);
      return new Promise<MirrorSpaceAdmission>((resolve) => answers.push(resolve));
    },
    availableWidth: 320,
  });
  expect(ui.text()).toContain("Spaces");
  expect(ui.buttons().map((button) => button.getAttribute("aria-label"))).toEqual([
    "Space 1",
    "Space 2, current",
    "Space 3",
  ]);
  // The current desktop is marked and disabled; the marker never moves locally.
  expect(ui.buttons()[1]?.getAttribute("aria-selected")).toBe("true");
  expect(ui.buttons()[1]?.disabled).toBe(true);

  ui.press("Space 3");
  expect(requests).toEqual([
    {
      kind: "selectSpace",
      ownership: OWNERSHIP,
      revision: NATIVE_PAYLOAD.revision,
      space: "3",
    },
  ]);
  // One tap at a time: a second press while the first is unanswered does nothing.
  ui.press("Space 1");
  expect(requests).toHaveLength(1);

  await act(async () => answers[0]?.({ outcome: "sent" }));
  expect(ui.text()).not.toContain("changed");
  // Sent settles the guard; the Mac's later offer is the only thing that moves
  // the marker, so the row still shows the old current.
  expect(ui.buttons()[1]?.getAttribute("aria-selected")).toBe("true");
  ui.unmount();
});

it("shows the stale note only for a returned stale", async () => {
  let answer: ((admission: MirrorSpaceAdmission) => void) | undefined;
  const ui = render({
    spaces: NATIVE_PAYLOAD,
    canSelect: true,
    ownership: OWNERSHIP,
    onSelect: () => new Promise<MirrorSpaceAdmission>((resolve) => (answer = resolve)),
    availableWidth: 320,
  });
  ui.press("Space 1");
  await act(async () => answer?.({ outcome: "stale" }));
  expect(ui.text()).toContain("The Mac’s desktops changed. Choose the desktop again.");
  ui.unmount();
});

it("keeps the row inert and marks the desktop while a switch runs", () => {
  const requests: MirrorSpaceRequest[] = [];
  const ui = render({
    spaces: NATIVE_PAYLOAD,
    // The Mac suspended the grant: no capability, but the row stays listed.
    canSelect: false,
    ownership: OWNERSHIP,
    onSelect: (request) => {
      requests.push(request);
      return { outcome: "sent" } as const;
    },
    availableWidth: 320,
    switching: "3",
  });
  expect(ui.text()).toContain("Spaces");
  // The row marks the tapped desktop and every chip is inert meanwhile.
  expect(ui.host.querySelectorAll("[data-switching]")).toHaveLength(1);
  for (const button of ui.buttons()) expect(button.disabled).toBe(true);
  ui.press("Space 1");
  expect(requests).toHaveLength(0);
  ui.unmount();
  // Without the offer that lists it, the switching mark shows nothing.
  const gone = render({
    spaces: { ...NATIVE_PAYLOAD, ids: ["1", "2"] },
    canSelect: false,
    ownership: OWNERSHIP,
    onSelect: (request) => {
      requests.push(request);
      return { outcome: "sent" } as const;
    },
    availableWidth: 320,
    switching: "3",
  });
  expect(gone.text()).not.toContain("Spaces");
  gone.unmount();
});

it("hides without a capability, an ownership, a receiver or a whole offer", () => {
  const valid = {
    spaces: NATIVE_PAYLOAD,
    canSelect: true,
    ownership: OWNERSHIP,
    onSelect: () => ({ outcome: "sent" }) as const,
    availableWidth: 320,
  };
  for (const props of [
    { ...valid, canSelect: false },
    { ...valid, canSelect: undefined },
    { ...valid, ownership: undefined },
    { ...valid, ownership: "" },
    { ...valid, onSelect: undefined },
    // An older Mac sends no switch marker: the row would drop the tap.
    { ...valid, spaces: { ...NATIVE_PAYLOAD, consentSwitch: undefined } },
    { ...valid, spaces: { ...NATIVE_PAYLOAD, consentSwitch: 0 } },
    { ...valid, spaces: { ...NATIVE_PAYLOAD, current: "9" } },
    { ...valid, spaces: { ...NATIVE_PAYLOAD, ids: ["1", "01", "2"] } },
    { ...valid, spaces: { ...NATIVE_PAYLOAD, ids: ["2"] } },
  ]) {
    const ui = render(props);
    expect(ui.text()).not.toContain("Spaces");
    ui.unmount();
  }
});
