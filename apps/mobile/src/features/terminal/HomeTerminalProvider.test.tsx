import { act, useEffect, useLayoutEffect, useState, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { TerminalSelection } from "../connection/terminalSelection";
import type { HomeTerminalViewProps } from "./homeTerminalView";
import type { HomeTerminalRegistry } from "./homeTerminalRegistry";

const mocks = vi.hoisted(() => ({
  mounts: vi.fn(),
  unmounts: vi.fn(),
  renders: [] as HomeTerminalViewProps[],
  reserve: vi.fn(() => true),
  cancel: vi.fn(),
  sendKey: vi.fn(async () => true),
  registry: null as HomeTerminalRegistry | null,
}));

function RawView(props: HomeTerminalViewProps) {
  mocks.renders.push(props);
  useLayoutEffect(() => {
    mocks.mounts();
    return () => mocks.unmounts();
  }, []);
  return null;
}

vi.mock("expo", () => ({
  requireNativeView: () => RawView,
  requireOptionalNativeModule: () => ({
    reserveHomeTerminal: mocks.reserve,
    cancelHomeTerminal: mocks.cancel,
    sendHomeTerminalKey: mocks.sendKey,
  }),
}));

vi.mock("react-native", () => ({
  View: ({ children }: { children?: ReactNode }) => children ?? null,
  StyleSheet: {
    absoluteFill: { position: "absolute", left: 0, right: 0, top: 0, bottom: 0 },
    create: <T,>(styles: T) => styles,
  },
}));

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({
    appearance: { terminalFontSize: 10.5 },
    themeAppearance: "dark",
    themeId: "default",
    monoFontFamily: "monospace",
  }),
}));

vi.mock("./terminalTheme", () => ({
  getMobileTerminalTheme: () => ({
    background: "#000000",
    foreground: "#ffffff",
    mutedForeground: "#888888",
  }),
  buildGhosttyThemeConfig: () => "theme",
}));

import {
  HomeTerminalProvider,
  useHomeTerminalRegistry,
  useHomeTerminalSnapshot,
} from "./HomeTerminalProvider";

function Probe() {
  const registry = useHomeTerminalRegistry();
  useLayoutEffect(() => {
    mocks.registry = registry;
  });
  return null;
}

function Controller({
  selection,
  active,
}: {
  readonly selection: TerminalSelection;
  readonly active: boolean;
}) {
  const registry = useHomeTerminalRegistry();
  useHomeTerminalSnapshot();
  const [owner, setOwner] = useState<string | null>(null);
  useLayoutEffect(() => {
    const result = registry.open(selection);
    // oxlint-disable-next-line react/set-state-in-effect -- fixture mirrors the controller's native-backed open result
    if (result.kind === "opened") setOwner(result.owner);
  }, [registry, selection]);
  useLayoutEffect(() => {
    if (owner) registry.setRect(owner, { x: 0, y: 100, width: 300, height: 400 });
  }, [owner, registry]);
  useEffect(() => {
    if (!owner) return;
    if (active) registry.attach(owner);
    else registry.detach(owner);
    return () => registry.detach(owner);
  }, [active, owner, registry]);
  return null;
}

function Harness({
  route,
}: {
  readonly route: {
    readonly key: string;
    readonly selection: TerminalSelection;
    readonly active: boolean;
  } | null;
}) {
  return (
    <HomeTerminalProvider>
      <Probe />
      {route ? (
        <Controller key={route.key} selection={route.selection} active={route.active} />
      ) : null}
    </HomeTerminalProvider>
  );
}

function selection(
  owner: string,
  macId = "MACMACMACMACMAC1",
  revision = "rev-1",
): TerminalSelection {
  return { macId, revision, owner };
}

function setup() {
  mocks.mounts.mockClear();
  mocks.unmounts.mockClear();
  mocks.renders.length = 0;
  mocks.reserve.mockClear();
  mocks.reserve.mockReturnValue(true);
  mocks.cancel.mockClear();
  mocks.registry = null;
  const document = { nodeType: 9, addEventListener() {}, removeEventListener() {} };
  const container = {
    nodeType: 1,
    tagName: "DIV",
    namespaceURI: "http://www.w3.org/1999/xhtml",
    ownerDocument: document,
    addEventListener() {},
    removeEventListener() {},
  };
  vi.stubGlobal("document", document);
  vi.stubGlobal("window", { document, HTMLIFrameElement: EventTarget });
  vi.stubGlobal("expo", { getViewConfig: () => ({}) });
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const root = createRoot(container as unknown as HTMLElement);
  return {
    async render(node: ReactNode) {
      await act(async () => root.render(node));
    },
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
    },
  };
}

it("keeps the native view mounted across pop and push of the same Mac", async () => {
  await using screen = setup();
  const first = selection("owner-a");
  await screen.render(<Harness route={{ key: "route-1", selection: first, active: true }} />);

  expect(mocks.mounts).toHaveBeenCalledTimes(1);
  expect(mocks.reserve).toHaveBeenCalledExactlyOnceWith("owner-a", first.macId, first.revision);
  expect(mocks.renders.at(-1)?.viewerActive).toBe(true);
  expect(mocks.renders.at(-1)?.selection).toEqual(first);

  // Pop: the route unmounts, the session does not.
  await screen.render(<Harness route={null} />);
  expect(mocks.unmounts).not.toHaveBeenCalled();
  expect(mocks.renders.at(-1)?.viewerActive).toBe(false);
  expect(mocks.cancel).not.toHaveBeenCalled();

  // Push again for the same Mac and revision: resume the reserved owner.
  const resumed = selection("owner-b");
  await screen.render(<Harness route={{ key: "route-2", selection: resumed, active: true }} />);
  expect(mocks.mounts).toHaveBeenCalledTimes(1);
  expect(mocks.reserve).toHaveBeenCalledTimes(1);
  expect(mocks.renders.at(-1)?.viewerActive).toBe(true);
  expect(mocks.renders.at(-1)?.selection).toEqual(first);
});

it("refuses a different Mac while the hidden terminal is live", async () => {
  await using screen = setup();
  const first = selection("owner-a");
  await screen.render(<Harness route={{ key: "route-1", selection: first, active: true }} />);
  await screen.render(<Harness route={null} />);

  const other = selection("owner-b", "MACMACMACMACMAC2", "rev-2");
  await screen.render(<Harness route={{ key: "route-2", selection: other, active: true }} />);

  expect(mocks.reserve).toHaveBeenCalledTimes(1);
  expect(mocks.renders.at(-1)?.selection).toEqual(first);
  expect(mocks.renders.at(-1)?.viewerActive).toBe(false);
  expect(mocks.registry?.getSnapshot().session?.owner).toBe("owner-a");
});

it("ends the native view only from the explicit trash", async () => {
  await using screen = setup();
  const first = selection("owner-a");
  await screen.render(<Harness route={{ key: "route-1", selection: first, active: true }} />);

  await act(async () => mocks.registry?.end("owner-a"));
  expect(mocks.cancel).toHaveBeenCalledExactlyOnceWith("owner-a");
  expect(mocks.unmounts).toHaveBeenCalledTimes(1);
  expect(mocks.registry?.getSnapshot()).toEqual({
    session: null,
    ended: { key: `${first.macId}:${first.revision}`, phase: "closed" },
  });
});
