/**
 * The optional Expo capability: importing the Mirror facade and its view must
 * never throw, and every call stays inert when the native module, a method or
 * the native view is absent.
 */

import { act, createElement, Fragment } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const expo = vi.hoisted(() => ({
  native: null as unknown,
  viewThrows: true,
  stage: vi.fn(() => null),
  readSavedMacs: vi.fn(async () => ({ status: "ready", rows: [] })),
  navigation: { isFocused: () => true, canGoBack: () => true, addListener: () => () => {} },
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => expo.native,
  requireNativeView: () => {
    if (expo.viewThrows) throw new Error("no native view");
    return () => null;
  },
}));

vi.mock("@react-navigation/native", () => ({
  useIsFocused: () => true,
  useNavigation: () => expo.navigation,
}));
vi.mock("react-native", () => ({
  View: () => null,
  ActivityIndicator: () => null,
  Platform: { OS: "ios" },
  AppState: { currentState: "active", addEventListener: () => ({ remove: () => {} }) },
  AccessibilityInfo: {
    addEventListener: () => ({ remove: () => {} }),
    isReduceMotionEnabled: async () => false,
  },
}));
vi.mock("react-native-gesture-handler", () => ({
  Gesture: { Pan: () => ({}) },
  GestureDetector: () => null,
}));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/AppText", () => ({ AppText: () => null }));
vi.mock("../../components/ui/Button", () => ({ Button: () => null }));
vi.mock("../../components/ui/Dialog", () => ({ confirm: vi.fn() }));
vi.mock("../../components/ui/Menu", () => ({ Menu: () => null }));
vi.mock("../../connection/homePairing", () => ({
  home: { forgetHomeMac: vi.fn(), isHomePairingAvailable: () => true },
  readLocalNetworkAccess: () => "unknown",
}));
vi.mock("../../components/ui/ListSection", () => ({ ListSection: () => null }));
vi.mock("./MirrorStage", () => ({ MirrorStage: expo.stage }));
vi.mock("expo-secure-store", () => ({}));
vi.mock("../../state/preferences", () => ({ saveMobilePreferences: vi.fn() }));
vi.mock("../../state/use-atom-command", () => ({
  useAtomCommand: () => vi.fn(async () => ({ _tag: "Success" })),
}));
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "dark" }),
}));
vi.mock("../connection/DeviceArtwork", () => ({ DeviceArtwork: () => null }));
vi.mock("../connection/SavedMacActionsMenu", () => ({ SavedMacActionsMenu: () => null }));
vi.mock("../connection/savedMacsNative", () => ({
  readSavedMacs: expo.readSavedMacs,
  readSavedMacPeers: async () => null,
}));

async function loadMirror() {
  vi.resetModules();
  return import("../../../modules/appshare-mirror/src/index.ts");
}

it("imports and stays inert without the optional native module", async () => {
  expo.native = null;
  const mirror = await loadMirror();
  expect(await mirror.isHomeMirrorAvailable()).toBe(false);
  await expect(mirror.getAppShareMirror().getConnectionState()).rejects.toMatchObject({
    code: "notConnected",
  });
  // Both import-time exports exist without a native module or native view.
  expect(mirror.AppShareMirror).toBeDefined();
  expect(mirror.AppShareMirrorView).toBeDefined();
  const subscription = mirror.getAppShareMirror().addListener("onConnectionStateChanged", () => {});
  expect(typeof subscription.remove).toBe("function");
});

it("reports a missing named view even when Expo can return a React wrapper", async () => {
  const getViewConfig = vi.fn(() => null);
  expo.viewThrows = false;
  vi.stubGlobal("expo", { getViewConfig });
  try {
    const mirror = await loadMirror();
    expect(mirror.AppShareMirrorView).toBeDefined();
    expect(mirror.getOptionalAppShareMirrorView()).toBeNull();
    expect(getViewConfig).toHaveBeenCalledExactlyOnceWith("AppShareMirror", "Mirror");
  } finally {
    expo.viewThrows = true;
    vi.unstubAllGlobals();
  }
});

it("keeps the legacy bridge callable when the native route methods are absent", async () => {
  const connect = vi.fn(async () => ({ macId: "mac-1", macName: "Studio" }));
  const stopSharing = vi.fn(async () => {});
  const disconnect = vi.fn(async () => {});
  expo.native = { connect, stopSharing, disconnect, isHomeMirrorAvailable: async () => true };
  const mirror = await loadMirror();
  const api = mirror.getAppShareMirror();
  expect(await mirror.isHomeMirrorAvailable()).toBe(false);
  await expect(api.connectRoute("mac-1", "attempt-1")).rejects.toMatchObject({
    code: "notConnected",
  });
  await expect(api.disconnectRoute("owner-1")).rejects.toMatchObject({ code: "notConnected" });
  expect(connect).not.toHaveBeenCalled();
  expect(disconnect).not.toHaveBeenCalled();
  await api.connect("mac-1");
  await api.stopSharing();
  await api.disconnect();
  expect(connect.mock.calls).toEqual([["mac-1"]]);
  expect(stopSharing.mock.calls).toEqual([[]]);
  expect(disconnect.mock.calls).toEqual([[]]);
});

it("passes required route arguments to a supporting native module", async () => {
  const prepareHomeRoute = vi.fn(async () => "attempt-1");
  const connectRoute = vi.fn(async () => ({ macId: "mac-1", macName: "Studio" }));
  const releaseRoute = vi.fn(async () => {});
  const beginRouteFocus = vi.fn(() => "focus-1");
  const endRouteFocus = vi.fn();
  const shareRoute = vi.fn(async () => {});
  const stopSharingRoute = vi.fn(async () => {});
  const disconnectRoute = vi.fn(async () => {});
  const native = {
    isHomeMirrorAvailable: async () => true,
    prepareHomeRoute,
    connectRoute,
    releaseRoute,
    beginRouteFocus,
    endRouteFocus,
    shareRoute,
    stopSharingRoute,
    disconnectRoute,
  };
  expo.native = native;
  const mirror = await loadMirror();
  expect(await mirror.isHomeMirrorAvailable()).toBe(true);
  const api = mirror.getAppShareMirror();
  const attempt = await api.prepareHomeRoute("mac-1", "r1");
  await api.connectRoute("mac-1", attempt, "Studio");
  await api.releaseRoute(attempt);
  const focus = api.beginRouteFocus("mac-1");
  expect(focus).toBe("focus-1");
  if (focus === undefined) throw new Error("The supporting bridge returned no focus");
  const screen = {
    target: "screen",
    displayId: "display-1",
    maxFrameRate: 0,
    maxStreamLongEdge: 1920,
  } as const;
  await api.shareRoute("owner-1", focus, screen);
  api.endRouteFocus(focus);
  await api.stopSharingRoute("owner-1");
  await api.disconnectRoute("owner-1");
  expect(prepareHomeRoute.mock.calls).toEqual([["mac-1", "r1"]]);
  expect(connectRoute.mock.calls).toEqual([["mac-1", "attempt-1", "Studio"]]);
  expect(releaseRoute.mock.calls).toEqual([["attempt-1"]]);
  expect(beginRouteFocus.mock.calls).toEqual([["mac-1"]]);
  expect(endRouteFocus.mock.calls).toEqual([["focus-1"]]);
  expect(shareRoute.mock.calls).toEqual([["owner-1", "focus-1", screen]]);
  expect(stopSharingRoute.mock.calls).toEqual([["owner-1"]]);
  expect(disconnectRoute.mock.calls).toEqual([["owner-1"]]);
  Reflect.deleteProperty(native, "prepareHomeRoute");
  Object.assign(native, { prepareRoute: prepareHomeRoute });
  expect(await mirror.isHomeMirrorAvailable()).toBe(false);
});

it("normalizes a refused native focus lease to an absent ticket", async () => {
  expo.native = { beginRouteFocus: () => null };
  const mirror = await loadMirror();
  expect(mirror.getAppShareMirror().beginRouteFocus("mac-1")).toBeUndefined();
});

it.each(["disabled", "rejected", "missing"])(
  "reads saved Macs but skips direct route admission when the Mirror gate is %s",
  async (mode) => {
    const getConnectionState = vi.fn();
    const routeCall = vi.fn();
    expo.native = {
      ...(mode === "missing"
        ? {}
        : {
            isHomeMirrorAvailable: async () => {
              if (mode === "rejected") throw new Error("unavailable");
              return false;
            },
          }),
      getConnectionState,
      prepareHomeRoute: routeCall,
      connectRoute: routeCall,
      releaseRoute: routeCall,
      beginRouteFocus: routeCall,
      endRouteFocus: routeCall,
      shareRoute: routeCall,
      stopSharingRoute: routeCall,
      disconnectRoute: routeCall,
    };
    expo.stage.mockClear();
    expo.readSavedMacs.mockClear();
    vi.resetModules();
    const { MirrorRouteScreen } = await import("./MirrorRouteScreen");
    const { SavedMacMirrorSection } = await import("../connection/SavedMacMirrorSection");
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
    vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
    const root = createRoot(container as unknown as HTMLElement);
    try {
      await act(async () => {
        root.render(
          createElement(
            Fragment,
            null,
            createElement(MirrorRouteScreen, {
              route: {
                name: "Mirror",
                key: "mirror-1",
                params: { selection: { macId: "mac-1", revision: "r1" } },
              },
            }),
            createElement(SavedMacMirrorSection),
          ),
        );
      });
      expect(expo.stage).not.toHaveBeenCalled();
      expect(expo.readSavedMacs).toHaveBeenCalledOnce();
      expect(getConnectionState).not.toHaveBeenCalled();
      expect(routeCall).not.toHaveBeenCalled();
    } finally {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    }
  },
);
