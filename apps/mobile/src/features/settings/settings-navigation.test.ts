/**
 * Table tests for `settings-navigation`: route classification, when Settings is
 * open, link restore, page replacement, link actions and leaving a page. Each
 * row asserts the whole state; rows that change state also check route identity.
 */

import type { NavigationState, PartialState } from "@react-navigation/native";
import { describe, expect, test, vi } from "vite-plus/test";

import type { RootStackNavigation } from "../../lib/root-stack-reset";
import {
  isSettingsRoute,
  leaveSettingsPage,
  restoreSettingsLinkState,
  settingsLinkAction,
  settingsNavigationState,
  settingsOpenIn,
  type SettingsPageName,
} from "./settings-navigation";

// The mobile app's `RootStackParamList` does not declare every route name used by the issue's
// table (`SettingsNetwork`, `SettingsLegal`, `SettingsAuth`, `SettingsWaitlist`, `Home`). The
// helpers only compare plain `{ name, key?, params? }` routes and never look them up in the
// param list, so the rows type only the page name through `SettingsPageName`.
const network = "SettingsNetwork" as unknown as SettingsPageName;

type SimpleRoute = { readonly name: string; readonly key?: string; readonly params?: object };
type SimpleState = { readonly index: number; readonly routes: SimpleRoute[] };
type LinkRoute = SimpleRoute & { readonly state?: object };

const named = (...names: string[]): SimpleRoute[] => names.map((name) => ({ name }));

function partialState(
  routes: SimpleRoute[],
  index = routes.length - 1,
): PartialState<NavigationState> {
  return { routes, index } as unknown as PartialState<NavigationState>;
}

function linkState(routes: LinkRoute[]): PartialState<NavigationState> {
  return { routes, index: routes.length - 1 } as unknown as PartialState<NavigationState>;
}

describe("isSettingsRoute", () => {
  test.each([
    { name: "Settings", expected: true },
    { name: "SettingsAppearance", expected: true },
    { name: "SettingsLegal", expected: false },
    { name: "SettingsAuth", expected: false },
    { name: "SettingsWaitlist", expected: false },
    { name: "Home", expected: false },
  ])("$name -> $expected", ({ name, expected }) => {
    expect(isSettingsRoute(name)).toBe(expected);
  });
});

describe("settingsOpenIn", () => {
  test.each([
    { routes: [], expected: false },
    { routes: [{ name: "Settings" }], expected: true },
    {
      routes: [{ name: "Home" }, { name: "Settings" }, { name: "SettingsAppearance" }],
      expected: true,
    },
    { routes: [{ name: "SettingsAppearance" }], expected: false },
    {
      routes: [{ name: "Settings" }, { name: "SettingsAppearance" }, { name: "Home" }],
      expected: false,
    },
    { routes: [{ name: "Settings" }, { name: "SettingsLegal" }], expected: false },
  ])("$routes -> $expected", ({ routes, expected }) => {
    expect(settingsOpenIn(routes)).toBe(expected);
  });
});

describe("restoreSettingsLinkState", () => {
  test.each<{
    readonly name: string;
    readonly inputNames: readonly string[] | undefined;
    readonly page: SettingsPageName | undefined;
    readonly expectedNames: readonly string[] | undefined;
    readonly expectedIndex: number | undefined;
    readonly sameState?: boolean;
    readonly reused?: readonly string[];
  }>([
    {
      name: "no state returns undefined",
      inputNames: undefined,
      page: network,
      expectedNames: undefined,
      expectedIndex: undefined,
    },
    {
      name: "a Home-only state without a Settings route is the same state object",
      inputNames: ["Home"],
      page: network,
      expectedNames: ["Home"],
      expectedIndex: 0,
      sameState: true,
    },
    {
      name: "a Settings page on its own gets the Settings list inserted before it",
      inputNames: ["SettingsAppearance"],
      page: "SettingsAppearance",
      expectedNames: ["Settings", "SettingsAppearance"],
      expectedIndex: 1,
      reused: ["SettingsAppearance"],
    },
    {
      name: "a bare Settings list gets the linked page pushed after it",
      inputNames: ["Settings"],
      page: network,
      expectedNames: ["Settings", "SettingsNetwork"],
      expectedIndex: 1,
      reused: ["Settings"],
    },
    {
      name: "a bare Settings list without a page is the same state object",
      inputNames: ["Home", "Settings"],
      page: undefined,
      expectedNames: ["Home", "Settings"],
      expectedIndex: 1,
      sameState: true,
    },
    {
      name: "a Settings page above Home gets the Settings list inserted before the page",
      inputNames: ["Home", "SettingsAppearance"],
      page: "SettingsAppearance",
      expectedNames: ["Home", "Settings", "SettingsAppearance"],
      expectedIndex: 2,
      reused: ["Home", "SettingsAppearance"],
    },
  ])("$name", ({ inputNames, page, expectedNames, expectedIndex, sameState, reused = [] }) => {
    const state = inputNames ? partialState(named(...inputNames)) : undefined;
    const result = restoreSettingsLinkState(state, page);

    if (!expectedNames) {
      expect(result).toBeUndefined();
      return;
    }

    const expected = {
      ...state,
      routes: named(...expectedNames),
      index: expectedIndex,
    };
    expect(result).toEqual(expected);

    if (sameState) {
      expect(result).toBe(state);
    } else {
      for (const name of reused) {
        const input = state?.routes.find((route) => route.name === name);
        const output = result?.routes.find((route) => route.name === name);
        expect(output).toBe(input);
      }
    }
  });
});

describe("settingsNavigationState", () => {
  const appearancePage = { key: "k1", name: "SettingsAppearance", params: { a: 1 } };
  const appearanceStack: SimpleState = {
    index: 2,
    routes: [{ name: "Home" }, { name: "Settings" }, appearancePage],
  };

  test.each<{
    readonly name: string;
    readonly state: SimpleState;
    readonly page: SettingsPageName | undefined;
    readonly params?: object;
    readonly key?: string;
    readonly expected: SimpleState;
    readonly reused?: readonly string[];
    readonly replaced?: readonly string[];
    readonly expectedKey?: string;
  }>([
    {
      name: "a page above the list is dropped when no page is requested",
      state: { index: 2, routes: named("Home", "Settings", "SettingsAppearance") },
      page: undefined,
      expected: { index: 1, routes: named("Home", "Settings") },
      reused: ["Home", "Settings"],
    },
    {
      name: "Home is put below Settings regardless of their input order",
      state: { index: 1, routes: named("Settings", "Home") },
      page: undefined,
      expected: { index: 1, routes: named("Home", "Settings") },
      reused: ["Home", "Settings"],
    },
    {
      name: "an empty state builds Home, Settings and the page with params",
      state: { index: 0, routes: [] },
      page: network,
      params: { a: 1 },
      expected: {
        index: 2,
        routes: [
          { name: "Home" },
          { name: "Settings" },
          { name: "SettingsNetwork", params: { a: 1 } },
        ],
      },
    },
    {
      name: "an existing page with unchanged params is reused by identity and keeps its key",
      state: appearanceStack,
      page: "SettingsAppearance",
      params: { a: 1 },
      key: "new",
      expected: {
        index: 2,
        routes: [{ name: "Home" }, { name: "Settings" }, appearancePage],
      },
      reused: ["Home", "Settings", "SettingsAppearance"],
    },
    {
      name: "an existing page with changed params becomes a new route object",
      state: appearanceStack,
      page: "SettingsAppearance",
      params: { a: 2 },
      expected: {
        index: 2,
        routes: [
          { name: "Home" },
          { name: "Settings" },
          { name: "SettingsAppearance", params: { a: 2 } },
        ],
      },
      reused: ["Home", "Settings"],
      replaced: ["SettingsAppearance"],
    },
    {
      name: "a new page route gets the supplied key and page name",
      state: { index: 1, routes: named("Home", "Settings") },
      page: network,
      params: undefined,
      key: "new-key",
      expected: {
        index: 2,
        routes: [
          { name: "Home" },
          { name: "Settings" },
          { name: "SettingsNetwork", key: "new-key" },
        ],
      },
      reused: ["Home", "Settings"],
      expectedKey: "new-key",
    },
  ])("$name", ({ state, page, params, key, expected, reused = [], replaced = [], expectedKey }) => {
    const result = settingsNavigationState(state, page, params, key);

    expect(result).toEqual(expected);

    for (const name of reused) {
      const input = state.routes.find((route) => route.name === name);
      const output = result.routes.find((route) => route.name === name);
      expect(output).toBe(input);
    }
    for (const name of replaced) {
      const input = state.routes.find((route) => route.name === name);
      const output = result.routes.find((route) => route.name === name);
      expect(output).not.toBe(input);
    }
    if (expectedKey) {
      expect(result.routes.at(-1)?.key).toBe(expectedKey);
      expect(result.routes.at(-1)?.name).toBe(page);
    }
  });
});

describe("settingsLinkAction", () => {
  const rootState: NavigationState = {
    key: "root",
    index: 1,
    routeNames: ["Home", "Settings"],
    routes: [{ name: "Home" }, { name: "Settings" }],
    stale: false,
    type: "stack",
  } as unknown as NavigationState;

  test.each<{
    readonly name: string;
    readonly current: NavigationState | undefined;
    readonly top: LinkRoute;
    readonly expectedPage?: SettingsPageName | undefined;
    readonly expectedParams?: object;
    readonly resets: boolean;
  }>([
    {
      name: "no current state returns undefined",
      current: undefined,
      top: { name: "SettingsAppearance" },
      resets: false,
    },
    {
      name: "a Settings page resets the root stack with its params",
      current: rootState,
      top: { name: "SettingsAppearance", params: { a: 1 } },
      expectedPage: "SettingsAppearance",
      expectedParams: { a: 1 },
      resets: true,
    },
    {
      name: "a bare Settings link resets with page undefined",
      current: rootState,
      top: { name: "Settings" },
      expectedPage: undefined,
      resets: true,
    },
    {
      name: "a Settings modal returns undefined",
      current: rootState,
      top: { name: "SettingsLegal" },
      resets: false,
    },
    {
      name: "a non-Settings route returns undefined",
      current: rootState,
      top: { name: "Home" },
      resets: false,
    },
    {
      name: "a linked route with its own state returns undefined",
      current: rootState,
      top: { name: "SettingsAppearance", state: {} },
      resets: false,
    },
  ])("$name", ({ current, top, expectedPage, expectedParams, resets }) => {
    const action = settingsLinkAction(linkState([top]), current);

    if (!resets) {
      expect(action).toBeUndefined();
      return;
    }

    expect(action).toEqual({
      type: "RESET",
      target: "root",
      payload: settingsNavigationState(current!, expectedPage, expectedParams),
    });

    if (top.params === undefined) {
      expect(action?.payload.routes.at(-1)).toEqual({ name: "Settings" });
    } else {
      expect(action?.payload.routes.at(-1)).toEqual({
        name: top.name,
        params: top.params,
      });
    }
  });
});

describe("leaveSettingsPage", () => {
  type Stub = {
    readonly navigation: RootStackNavigation & { readonly goBack: () => void };
    readonly dispatch: ReturnType<typeof vi.fn>;
    readonly goBack: ReturnType<typeof vi.fn>;
  };

  function navigationWith(state: NavigationState): Stub {
    const dispatch = vi.fn();
    const goBack = vi.fn();
    return {
      dispatch,
      goBack,
      navigation: { dispatch, goBack, getParent: () => undefined, getState: () => state },
    };
  }

  function stackState(names: readonly string[], index: number): NavigationState {
    return {
      key: "state-key",
      index,
      routeNames: [...new Set(names)],
      routes: named(...names),
      stale: false,
      type: "stack",
    } as unknown as NavigationState;
  }

  test.each([
    {
      name: "with columns, replaces the first page beside the list with the fallback",
      names: ["Home", "Settings", "SettingsAppearance"],
      index: 2,
      columns: true,
      resets: true,
    },
    {
      name: "without columns, goes back",
      names: ["Home", "Settings", "SettingsAppearance"],
      index: 2,
      columns: false,
      resets: false,
    },
    {
      name: "with columns but no Settings list under the page, goes back",
      names: ["Home", "SettingsAppearance"],
      index: 1,
      columns: true,
      resets: false,
    },
  ])("$name", ({ names, index, columns, resets }) => {
    const state = stackState(names, index);
    const { navigation, dispatch, goBack } = navigationWith(state);

    leaveSettingsPage(navigation, columns, network);

    if (!resets) {
      expect(goBack).toHaveBeenCalledTimes(1);
      expect(dispatch).not.toHaveBeenCalled();
      return;
    }

    expect(goBack).not.toHaveBeenCalled();
    expect(dispatch).toHaveBeenCalledTimes(1);
    expect(dispatch).toHaveBeenCalledWith({
      type: "RESET",
      target: "state-key",
      payload: settingsNavigationState(state, network),
    });
    expect(dispatch.mock.calls[0]?.[0]?.payload).toEqual({
      ...state,
      index: 2,
      routes: [{ name: "Home" }, { name: "Settings" }, { name: "SettingsNetwork" }],
    });
  });
});
