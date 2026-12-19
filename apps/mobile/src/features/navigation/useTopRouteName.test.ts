import { expect, it, vi } from "vite-plus/test";

// The walk is pure; the hook's navigation module drags in react-native's Flow source.
vi.mock("@react-navigation/native", () => ({ useNavigation: () => undefined }));

import { topRouteName } from "./useTopRouteName";

type Case = {
  readonly name: string;
  readonly state: Parameters<typeof topRouteName>[0];
  readonly expected: string | undefined;
};

const cases: ReadonlyArray<Case> = [
  { name: "no state", state: undefined, expected: undefined },
  { name: "an empty state", state: {}, expected: undefined },
  { name: "no routes", state: { routes: [] }, expected: undefined },
  {
    name: "one route without an index is on top",
    state: { routes: [{ name: "Connections" }] },
    expected: "Connections",
  },
  {
    name: "index 0 picks the first of two routes",
    state: { index: 0, routes: [{ name: "Connections" }, { name: "Settings" }] },
    expected: "Connections",
  },
  {
    name: "no index picks the last of two routes",
    state: { routes: [{ name: "Connections" }, { name: "Settings" }] },
    expected: "Settings",
  },
  {
    name: "an index past the end has no route",
    state: { index: 2, routes: [{ name: "Connections" }, { name: "Settings" }] },
    expected: undefined,
  },
  {
    name: "a route whose state has no routes keeps its own name",
    state: { routes: [{ name: "Settings", state: {} }] },
    expected: "Settings",
  },
  {
    name: "a nested route wins over its parent",
    state: { routes: [{ name: "Settings", state: { routes: [{ name: "Appearance" }] } }] },
    expected: "Appearance",
  },
  {
    name: "three nested levels reach the innermost name",
    state: {
      routes: [
        {
          name: "Settings",
          state: { routes: [{ name: "Appearance", state: { routes: [{ name: "Theme" }] } }] },
        },
      ],
    },
    expected: "Theme",
  },
  {
    name: "the chosen child's own state is walked to the deepest name",
    state: {
      index: 0,
      routes: [
        {
          name: "Settings",
          state: {
            index: 1,
            routes: [
              { name: "Appearance" },
              { name: "Network", state: { routes: [{ name: "Proxy" }] } },
            ],
          },
        },
        { name: "Mirror" },
      ],
    },
    expected: "Proxy",
  },
];

it.each(cases)("topRouteName: $name", ({ state, expected }) => {
  expect(topRouteName(state)).toBe(expected);
});
