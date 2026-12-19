/**
 * The Android root reset: it keeps only Connections, first match wins, and
 * leaves the rest of the navigation state untouched.
 */

import type { NavigationState } from "@react-navigation/native";
import { expect, test } from "vite-plus/test";

import { androidWorkspaceNavigationState } from "./android-workspace-navigation";

type Route = { key?: string; name: string };

function route(key: string, name: string): Route {
  return { key, name };
}

type StateOverrides = { key: string; type: string; stale: boolean };

function state(
  routes: readonly Route[],
  index: number,
  overrides: Partial<StateOverrides> = {},
): NavigationState {
  return {
    key: "root",
    index,
    routeNames: routes.map((entry) => entry.name),
    routes,
    type: "stack",
    stale: false,
    ...overrides,
  } as unknown as NavigationState;
}

const CONNECTIONS_FIRST = route("connections-first", "Connections");
const CONNECTIONS_SECOND = route("connections-second", "Connections");
const SETTINGS = route("settings", "Settings");
const MIRROR = route("mirror", "Mirror");

type Case = {
  name: string;
  input: NavigationState;
  expected: { index: number; routes: readonly Route[] };
  /** Top-level fields the reset must carry over untouched. */
  preserved?: Partial<Record<keyof NavigationState, unknown>>;
  check?: (
    result: ReturnType<typeof androidWorkspaceNavigationState>,
    input: NavigationState,
  ) => void;
};

const cases: Case[] = [
  {
    name: "three routes at index 2 reset to the first Connections route",
    input: state([CONNECTIONS_FIRST, SETTINGS, MIRROR], 2),
    expected: { index: 0, routes: [CONNECTIONS_FIRST] },
  },
  {
    name: "Connections second keeps that route object and its key",
    input: state([SETTINGS, CONNECTIONS_SECOND, MIRROR], 1),
    expected: { index: 0, routes: [CONNECTIONS_SECOND] },
    check: (result) => {
      expect(result.routes[0]).toBe(CONNECTIONS_SECOND);
    },
  },
  {
    name: "routes without Connections get a new bare Connections route",
    input: state([SETTINGS, MIRROR], 1),
    expected: { index: 0, routes: [{ name: "Connections" }] },
  },
  {
    name: "empty routes get a new bare Connections route",
    input: state([], 0),
    expected: { index: 0, routes: [{ name: "Connections" }] },
  },
  {
    name: "key, type and stale are preserved",
    input: state([SETTINGS], 0, { key: "kept-key", type: "tab", stale: true }),
    expected: { index: 0, routes: [{ name: "Connections" }] },
    preserved: { key: "kept-key", type: "tab", stale: true },
  },
  {
    name: "the routes array is new and the kept route is the input object",
    input: state([SETTINGS, CONNECTIONS_FIRST], 1),
    expected: { index: 0, routes: [CONNECTIONS_FIRST] },
    check: (result, input) => {
      expect(result.routes).not.toBe(input.routes);
      expect(result.routes[0]).toBe(input.routes[1]);
    },
  },
];

test.each(cases)("$name", ({ input, expected, preserved, check }) => {
  const result = androidWorkspaceNavigationState(input);
  expect(result.index).toBe(expected.index);
  expect(result.routes).toEqual(expected.routes);
  if (preserved) expect(result).toMatchObject(preserved);
  check?.(result, input);
});
