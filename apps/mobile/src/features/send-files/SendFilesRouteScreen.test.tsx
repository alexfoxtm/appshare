// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { HomeFilesEvent } from "./sendFilesContract";

type ConfirmRequest = {
  title: string;
  message: string;
  confirmText: string;
  cancelText?: string;
  destructive?: boolean;
  onCancel?: () => void;
  onConfirm: () => void;
};

type ViewProps = {
  readonly title: string;
  readonly stateLine?: string;
  readonly notice?: { readonly text: string; readonly tone: "warning" | "error" };
  readonly guidance: readonly string[];
  readonly progress?: { readonly label: string; readonly percent: number };
  readonly primary: {
    readonly label: string;
    readonly onPress: () => void;
    readonly disabled?: boolean;
  };
  readonly secondary?: {
    readonly label: string;
    readonly onPress: () => void;
    readonly disabled?: boolean;
  };
  readonly items: readonly {
    readonly id: string;
    readonly name: string;
    readonly detail: string;
    readonly action?: { readonly label: string; readonly onPress: () => void };
  }[];
};

const state = vi.hoisted(() => ({
  native: null as unknown,
  events: new Set<(event: HomeFilesEvent) => void>(),
  navListeners: {} as Record<string, Array<(event: unknown) => void>>,
  prevent: null as null | ((options: { data: { action: unknown } }) => void),
  confirms: [] as ConfirmRequest[],
  alerts: [] as { title: string; message?: string }[],
  announcements: [] as string[],
  viewProps: null as ViewProps | null,
  focused: true,
  canGoBack: true,
  goBack: vi.fn(),
  dispatch: vi.fn(),
  navigate: vi.fn(),
  // One stable navigation object, as a real navigator gives every render.
  navigation: {
    isFocused: () => state.focused,
    canGoBack: () => state.canGoBack,
    goBack: () => state.goBack(),
    navigate: (...args: unknown[]) => state.navigate(...args),
    dispatch: (action: unknown) => state.dispatch(action),
    addListener: (event: string, listener: (payload: unknown) => void) => {
      (state.navListeners[event] ??= []).push(listener);
      return () => {
        state.navListeners[event] = (state.navListeners[event] ?? []).filter(
          (entry) => entry !== listener,
        );
      };
    },
  },
}));

vi.mock("expo", () => ({ requireOptionalNativeModule: () => state.native }));

vi.mock("@react-navigation/native", () => ({
  useIsFocused: () => state.focused,
  // The real hook also registers this route in the PreventRemove context so
  // native-stack holds its dismissal; the route's contract is the callback.
  usePreventRemove: (
    prevent: boolean,
    callback: (options: { data: { action: unknown } }) => void,
  ) => {
    state.prevent = prevent ? callback : null;
  },
  useNavigation: () => state.navigation,
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    AccessibilityInfo: {
      announceForAccessibility: (text: string) => state.announcements.push(text),
    },
    ActivityIndicator: () => null,
    View: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("div", null, props.children),
  };
});

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));

vi.mock("../../components/ui/Dialog", () => ({
  confirm: (request: ConfirmRequest) => state.confirms.push(request),
  alert: (title: string, message?: string) => state.alerts.push({ title, message }),
}));
vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});
vi.mock("../../components/ui/Button", async () => {
  const React = await import("react");
  return {
    Button: (props: { readonly label: string; readonly onPress: () => void }) =>
      React.createElement("button", { onClick: props.onPress }, props.label),
  };
});
vi.mock("./SendFilesView", () => ({
  SendFilesView: (props: ViewProps) => {
    state.viewProps = props;
    return null;
  },
}));

function fakeNative() {
  return {
    openHomeFiles: vi.fn(),
    pickHomeFiles: vi.fn(async () => ({ added: 1, refused: 0 })),
    adoptHomeFileDrop: vi.fn(async () => ["1", "2"]),
    discardHomeFileDrop: vi.fn(),
    removeHomeFile: vi.fn(),
    sendHomeFiles: vi.fn(),
    stopHomeFiles: vi.fn(),
    closeHomeFiles: vi.fn(),
    addListener: vi.fn((_event: string, listener: (event: HomeFilesEvent) => void) => {
      state.events.add(listener);
      return {
        remove: () => {
          state.events.delete(listener);
        },
      };
    }),
  };
}

async function fresh() {
  vi.resetModules();
  const selectionModule = await import("./sendFilesSelection");
  const { SendFilesRouteScreen } = await import("./SendFilesRouteScreen");
  return { beginSend: selectionModule.beginSend, SendFilesRouteScreen };
}

async function mount(
  row: { macId: string; revision: string; name: string; dropToken?: string } = {
    macId: "mac-1",
    revision: "r1",
    name: "Studio",
  },
) {
  state.events = new Set();
  state.navListeners = {};
  state.prevent = null;
  state.confirms = [];
  state.alerts = [];
  state.announcements = [];
  state.viewProps = null;
  state.focused = true;
  state.canGoBack = true;
  state.goBack.mockClear();
  state.dispatch.mockClear();
  state.navigate.mockClear();
  const native = fakeNative();
  state.native = native;
  const { beginSend, SendFilesRouteScreen } = await fresh();
  const selection = beginSend(row);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(
      createElement(SendFilesRouteScreen, {
        route: { name: "SendFiles", key: "send-1", params: { selection } },
      } as never),
    );
  });
  return {
    native,
    selection,
    beginSend,
    rerender: async (next: typeof selection) =>
      act(async () => {
        root.render(
          createElement(SendFilesRouteScreen, {
            route: { name: "SendFiles", key: "send-1", params: { selection: next } },
          } as never),
        );
      }),
    deliver: async (event: HomeFilesEvent) =>
      act(async () => {
        for (const listener of state.events) listener(event);
      }),
    unmount: async () => act(async () => root.unmount()),
  };
}

it("opens one run on mount and closes it on leave", async () => {
  const { native, selection, unmount } = await mount();
  expect(native.openHomeFiles).toHaveBeenCalledWith(selection.owner, "mac-1", "r1");
  expect(state.viewProps?.stateLine).toBe("Connecting to Studio…");
  await unmount();
  expect(native.closeHomeFiles).toHaveBeenCalledWith(selection.owner);
});

it("opens the files browser from the screen's own list", async () => {
  const { unmount } = await mount();
  const row = state.viewProps?.items.find((item) => item.id === "device-files");
  expect(row?.name).toBe("Device files");
  await act(async () => row?.action?.onPress());
  expect(state.navigate).toHaveBeenCalledWith("Files");
  await unmount();
});

it("keeps the run while the route is covered and closes it on unmount", async () => {
  const { native, selection, rerender, unmount } = await mount();
  expect(native.openHomeFiles).toHaveBeenCalledOnce();
  state.focused = false;
  await rerender(selection);
  // A covering route is not an exit: iOS retires an owner for good on close.
  expect(native.closeHomeFiles).not.toHaveBeenCalled();
  expect(native.openHomeFiles).toHaveBeenCalledOnce();
  await unmount();
  expect(native.closeHomeFiles).toHaveBeenCalledOnce();
});

it("has no dead entry when native cannot open a run", async () => {
  state.native = null;
  state.viewProps = null;
  const { beginSend, SendFilesRouteScreen } = await fresh();
  const selection = beginSend({ macId: "mac-1", revision: "r1", name: "Studio" });
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(
      createElement(SendFilesRouteScreen, {
        route: { name: "SendFiles", key: "send-2", params: { selection } },
      } as never),
    );
  });
  expect(state.viewProps).toBeNull();
  await act(async () => root.unmount());
});

it("refuses a restored route that never had a press", async () => {
  state.native = fakeNative();
  state.viewProps = null;
  const { SendFilesRouteScreen } = await fresh();
  const container = document.createElement("div");
  const root = createRoot(container);
  const restored = { macId: "mac-1", revision: "r1", owner: 7, name: "Studio" };
  await act(async () => {
    root.render(
      createElement(SendFilesRouteScreen, {
        route: { name: "SendFiles", key: "send-3", params: { selection: restored } },
      } as never),
    );
  });
  expect(state.viewProps).toBeNull();
  await act(async () => root.unmount());
});

it("says a blocked link plainly and ends nothing on the other session", async () => {
  const { native, selection, unmount } = await mount();
  for (const [link, sentence] of [
    ["blocked-by-mirror", "Close Mirror first."],
    ["blocked-by-terminal", "End Terminal first."],
  ] as const) {
    await act(async () => {
      for (const listener of state.events)
        listener({ owner: selection.owner, link, sending: false, items: [] });
    });
    expect(state.viewProps?.stateLine).toBe(sentence);
    expect(state.viewProps?.primary.label).toBe("Try Again");
  }
  expect(native.stopHomeFiles).not.toHaveBeenCalled();
  expect(native.closeHomeFiles).not.toHaveBeenCalled();
  await unmount();
  expect(native.closeHomeFiles).toHaveBeenCalledWith(selection.owner);
});

it("shows the sending progress rounded down and omits it without a size", async () => {
  const { selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: true,
        items: [{ id: "1", name: "clip.mov", bytes: 1_000, state: "sending", sentBytes: 995 }],
      });
  });
  expect(state.viewProps?.progress).toEqual({ label: "clip.mov", percent: 99 });
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: true,
        items: [{ id: "1", name: "clip.mov", bytes: null, state: "sending", sentBytes: 995 }],
      });
  });
  expect(state.viewProps?.progress).toBeUndefined();
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: false,
        items: [{ id: "1", name: "clip.mov", bytes: 1_000, state: "sent", sentBytes: 995 }],
      });
  });
  expect(state.viewProps?.progress).toBeUndefined();
  await unmount();
});

it("keeps the run through a background stop and shows the model's words", async () => {
  const { native, selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: true,
        items: [{ id: "1", name: "clip.mov", bytes: 100, state: "sending", sentBytes: 40 }],
      });
  });
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "closed",
        sending: false,
        stop: "background",
        items: [
          {
            id: "1",
            name: "clip.mov",
            bytes: 100,
            state: "failed",
            sentBytes: 40,
            reason: "no-answer",
          },
        ],
      });
  });
  expect(state.viewProps?.stateLine).toContain("Sending stopped when you left AppShare");
  expect(native.closeHomeFiles).not.toHaveBeenCalled();
  await unmount();
  expect(native.closeHomeFiles).toHaveBeenCalledOnce();
});

it("never shows another Mac's run in a replaced route", async () => {
  const first = await mount();
  await first.deliver({
    owner: first.selection.owner,
    link: "ready",
    sending: false,
    items: [],
  });
  expect(state.viewProps?.stateLine).toContain("Files go to");

  const second = first.beginSend({ macId: "mac-2", revision: "r2", name: "Mini" });
  await first.rerender(second);
  await first.deliver({ owner: first.selection.owner, link: "locked", sending: false, items: [] });
  expect(state.viewProps?.stateLine).toBe("Connecting to Mini…");
  await first.unmount();
});

it("asks once before leaving a sending run, then stops and leaves", async () => {
  const { native, selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: true,
        items: [{ id: "1", name: "clip.mov", bytes: 100, state: "sending", sentBytes: 10 }],
      });
  });
  expect(state.prevent).not.toBeNull();
  const action = { type: "POP" };
  await act(async () => {
    state.prevent?.({ data: { action } });
    state.prevent?.({ data: { action } });
  });
  // One dialog at a time, however many times the removal is asked.
  expect(state.confirms).toHaveLength(1);
  expect(state.confirms[0]?.title).toBe("Stop sending?");
  await act(async () => state.confirms[0]?.onConfirm());
  expect(native.stopHomeFiles).toHaveBeenCalledWith(selection.owner);
  expect(state.dispatch).toHaveBeenCalledOnce();
  expect(state.dispatch).toHaveBeenCalledWith(action);
  await unmount();
});

it("Keep sending stays, and a later Back asks again", async () => {
  const { native, selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: true,
        items: [{ id: "1", name: "clip.mov", bytes: 100, state: "sending", sentBytes: 10 }],
      });
  });
  await act(async () => state.prevent?.({ data: { action: { type: "POP" } } }));
  expect(state.confirms).toHaveLength(1);
  await act(async () => state.confirms[0]?.onCancel?.());
  expect(native.stopHomeFiles).not.toHaveBeenCalled();
  expect(state.dispatch).not.toHaveBeenCalled();
  await act(async () => state.prevent?.({ data: { action: { type: "POP" } } }));
  expect(state.confirms).toHaveLength(2);
  await unmount();
});

it("leaves a run that is not sending without a question", async () => {
  const { selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({ owner: selection.owner, link: "ready", sending: false, items: [] });
  });
  expect(state.prevent).toBeNull();
  await unmount();
});

it("Stop and leave still leaves once when sending ends while the dialog is open", async () => {
  const { native, selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: true,
        items: [{ id: "1", name: "clip.mov", bytes: 100, state: "sending", sentBytes: 10 }],
      });
  });
  const action = { type: "POP" };
  await act(async () => state.prevent?.({ data: { action } }));
  expect(state.confirms).toHaveLength(1);
  // The run finishes under the dialog: nothing left to stop, but the answer
  // must still leave exactly once.
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: false,
        items: [{ id: "1", name: "clip.mov", bytes: 100, state: "sent", sentBytes: 100 }],
      });
  });
  await act(async () => state.confirms[0]?.onConfirm());
  expect(native.stopHomeFiles).not.toHaveBeenCalled();
  expect(state.dispatch).toHaveBeenCalledOnce();
  expect(state.dispatch).toHaveBeenCalledWith(action);
  await unmount();
});

it("Try Again reconnects the same run instead of closing it", async () => {
  const { native, selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({ owner: selection.owner, link: "unreachable", sending: false, items: [] });
  });
  expect(state.viewProps?.primary.label).toBe("Try Again");
  await act(async () => state.viewProps?.primary.onPress());
  // iOS retires a closed owner for good, so a retry never closes first.
  expect(native.closeHomeFiles).not.toHaveBeenCalled();
  expect(native.openHomeFiles).toHaveBeenCalledTimes(2);
  await unmount();
});

it("Send Remaining retries a refusal or a missing answer, never an unconfirmed item", async () => {
  const { native, selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: false,
        stop: "lost",
        items: [
          { id: "ready", name: "a.jpg", bytes: 10, state: "ready", sentBytes: 0 },
          {
            id: "no-answer",
            name: "b.jpg",
            bytes: 10,
            state: "failed",
            sentBytes: 0,
            reason: "no-answer",
          },
          {
            id: "refused",
            name: "c.jpg",
            bytes: 10,
            state: "failed",
            sentBytes: 0,
            reason: "refused",
          },
          {
            id: "unreadable",
            name: "d.jpg",
            bytes: 10,
            state: "failed",
            sentBytes: 0,
            reason: "unreadable",
          },
          { id: "unconfirmed", name: "e.jpg", bytes: 10, state: "unconfirmed", sentBytes: 10 },
        ],
      });
  });
  expect(state.viewProps?.primary.label).toBe("Send Remaining");
  await act(async () => state.viewProps?.primary.onPress());
  expect(native.sendHomeFiles).toHaveBeenCalledWith(selection.owner, [
    "ready",
    "no-answer",
    "refused",
  ]);
  await unmount();
});

it("an unconfirmed row sends again only through its own action", async () => {
  const { native, selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: false,
        items: [{ id: "1", name: "clip.mov", bytes: 10, state: "unconfirmed", sentBytes: 10 }],
      });
  });
  const row = state.viewProps?.items[0];
  expect(row?.action?.label).toBe("Send Again");
  await act(async () => row?.action?.onPress());
  expect(native.sendHomeFiles).toHaveBeenCalledWith(selection.owner, ["1"]);
  await unmount();
});

it("a pick that refused items says how many in one line", async () => {
  const { native, selection, unmount } = await mount();
  native.pickHomeFiles.mockResolvedValueOnce({ added: 0, refused: 3 });
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: false,
        items: [{ id: "1", name: "a.jpg", bytes: 10, state: "ready", sentBytes: 0 }],
      });
  });
  expect(state.viewProps?.secondary?.label).toBe("Add More");
  await act(async () => state.viewProps?.secondary?.onPress());
  expect(state.viewProps?.notice).toEqual({
    text: "3 items couldn't be added",
    tone: "warning",
  });
  await unmount();
});

it("at the cap Add More is disabled and the cap is the reason", async () => {
  const { selection, unmount } = await mount();
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: false,
        items: Array.from({ length: 50 }, (_, index) => ({
          id: String(index),
          name: `Image ${index}.jpg`,
          bytes: 10,
          state: "ready" as const,
          sentBytes: 0,
        })),
      });
  });
  expect(state.viewProps?.primary.label).toBe("Send");
  expect(state.viewProps?.secondary?.label).toBe("Add More");
  expect(state.viewProps?.secondary?.disabled).toBe(true);
  expect(state.viewProps?.notice).toEqual({
    text: "Up to 50 files per send",
    tone: "warning",
  });
  await unmount();
});

it("a picker that fails to open is shown as an error", async () => {
  const { native, selection, unmount } = await mount();
  native.pickHomeFiles.mockRejectedValueOnce(new Error("no activity"));
  await act(async () => {
    for (const listener of state.events)
      listener({
        owner: selection.owner,
        link: "ready",
        sending: false,
        items: [{ id: "1", name: "a.jpg", bytes: 10, state: "ready", sentBytes: 0 }],
      });
  });
  await act(async () => state.viewProps?.secondary?.onPress());
  expect(state.viewProps?.notice).toEqual({
    text: "Couldn't open the picker.",
    tone: "error",
  });
  await unmount();
});
it("adopts a dropped file set on the first snapshot and sends it", async () => {
  const { native, selection, deliver, unmount } = await mount({
    macId: "mac-1",
    revision: "r1",
    name: "Studio",
    dropToken: "drop-1",
  });
  // The drop waits for a snapshot from the run it belongs to.
  expect(native.adoptHomeFileDrop).not.toHaveBeenCalled();
  await deliver({ owner: selection.owner, link: "connecting", sending: false, items: [] });
  await act(async () => {});
  expect(native.adoptHomeFileDrop).toHaveBeenCalledWith(selection.owner, "drop-1");
  expect(native.sendHomeFiles).toHaveBeenCalledWith(selection.owner, ["1", "2"]);
  expect(state.alerts).toHaveLength(0);
  // One adoption per drop: the next snapshot sends nothing more.
  native.sendHomeFiles.mockClear();
  await deliver({ owner: selection.owner, link: "ready", sending: false, items: [] });
  await act(async () => {});
  expect(native.adoptHomeFileDrop).toHaveBeenCalledOnce();
  expect(native.sendHomeFiles).not.toHaveBeenCalled();
  await unmount();
});

it("says a dropped file set failed when the run takes none of it", async () => {
  const { native, selection, deliver, unmount } = await mount({
    macId: "mac-1",
    revision: "r1",
    name: "Studio",
    dropToken: "drop-lost",
  });
  native.adoptHomeFileDrop.mockResolvedValueOnce([]);
  await deliver({ owner: selection.owner, link: "ready", sending: false, items: [] });
  await act(async () => {});
  expect(state.alerts).toHaveLength(1);
  expect(native.sendHomeFiles).not.toHaveBeenCalled();
  await unmount();
});

it("says a dropped file set failed when the send cannot start", async () => {
  const { native, selection, deliver, unmount } = await mount({
    macId: "mac-1",
    revision: "r1",
    name: "Studio",
    dropToken: "drop-3",
  });
  native.sendHomeFiles.mockImplementationOnce(() => {
    throw new Error("module gone");
  });
  await deliver({ owner: selection.owner, link: "ready", sending: false, items: [] });
  await act(async () => {});
  expect(state.alerts).toHaveLength(1);
  await unmount();
});

it("closes a dropped file set that no run ever adopted", async () => {
  const { native, unmount } = await mount({
    macId: "mac-1",
    revision: "r1",
    name: "Studio",
    dropToken: "drop-2",
  });
  await unmount();
  expect(native.discardHomeFileDrop).toHaveBeenCalledWith("drop-2");
  expect(native.adoptHomeFileDrop).not.toHaveBeenCalled();
});
