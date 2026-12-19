/**
 * The root stack walk and its targeted reset: the state comes from the topmost
 * navigator, and every RESET names that state's key while going through the
 * navigation it was given.
 */

import type { NavigationState } from "@react-navigation/native";
import { describe, expect, it, vi } from "vite-plus/test";

import {
  dispatchRootStackReset,
  resetRootStack,
  rootStackState,
  type RootStackNavigation,
  type RootStackResetAction,
} from "./root-stack-reset";

function state(key: string): NavigationState {
  return {
    key,
    index: 0,
    routeNames: ["Home"],
    routes: [{ key: `${key}-home`, name: "Home" }],
    type: "stack",
    stale: false,
  };
}

const PAYLOAD: RootStackResetAction["payload"] = {
  index: 0,
  routes: [{ name: "Home" }],
};

function nav(input: {
  state?: NavigationState | undefined;
  parent?: RootStackNavigation | undefined;
  rootState?: NavigationState | undefined;
}): RootStackNavigation & { dispatched: RootStackResetAction[] } {
  const dispatched: RootStackResetAction[] = [];
  return {
    dispatch: (action) => {
      dispatched.push(action);
    },
    getParent: () => input.parent,
    getState: () => input.state,
    // A passed `rootState: undefined` is an empty root state, not an absent one.
    ...("rootState" in input ? { getRootState: () => input.rootState } : {}),
    dispatched,
  };
}

describe("rootStackState", () => {
  const LEAF = state("leaf");
  const MIDDLE = state("middle");
  const ROOT = state("root");
  const ROOT_STATE = state("root-state");
  const MIDDLE_ROOT_STATE = state("middle-root-state");

  const cases: [string, RootStackNavigation, NavigationState | undefined][] = [
    ["one node reads its own state", nav({ state: LEAF }), LEAF],
    [
      "leaf → middle → root reads the root's state",
      nav({ state: LEAF, parent: nav({ state: MIDDLE, parent: nav({ state: ROOT }) }) }),
      ROOT,
    ],
    [
      "the root's getRootState wins over its getState",
      nav({ parent: nav({ state: ROOT, rootState: ROOT_STATE }) }),
      ROOT_STATE,
    ],
    [
      "an empty getRootState falls back to the root's getState",
      nav({ parent: nav({ state: ROOT, rootState: undefined }) }),
      ROOT,
    ],
    [
      "a middle navigator's getRootState is ignored",
      nav({ parent: nav({ parent: nav({ state: ROOT }), rootState: MIDDLE_ROOT_STATE }) }),
      ROOT,
    ],
  ];

  it.each(cases)("%s", (_name, navigation, expected) => {
    expect(rootStackState(navigation)).toBe(expected);
  });
});

describe("dispatchRootStackReset", () => {
  const cases: [
    string,
    string,
    (target: NavigationState) => RootStackNavigation & { dispatched: RootStackResetAction[] },
  ][] = [
    [
      "a leaf records the RESET targeted at the root's key",
      "root-1",
      (target) => nav({ parent: nav({ state: target }) }),
    ],
    [
      "a root records the RESET targeted at its own key",
      "root-2",
      (target) => nav({ state: target }),
    ],
  ];

  it.each(cases)("%s", (_name, targetKey, navigationFor) => {
    const target = state(targetKey);
    const navigation = navigationFor(target);
    dispatchRootStackReset(navigation, target, PAYLOAD);
    expect(navigation.dispatched).toEqual([{ type: "RESET", payload: PAYLOAD, target: targetKey }]);
  });
});

describe("resetRootStack", () => {
  const ROOT_ONE = state("root-1");
  const ROOT_TWO = state("root-2");

  const cases: [
    string,
    () => RootStackNavigation & { dispatched: RootStackResetAction[] },
    NavigationState | undefined,
  ][] = [
    [
      "no state anywhere: nextState is not called and nothing is dispatched",
      () => nav({}),
      undefined,
    ],
    [
      "the root's state is handed to nextState and its key is the RESET target",
      () => nav({ state: ROOT_ONE }),
      ROOT_ONE,
    ],
    [
      "a leaf resolves the root's state and records the targeted RESET",
      () => nav({ parent: nav({ state: ROOT_TWO }) }),
      ROOT_TWO,
    ],
  ];

  it.each(cases)("%s", (_name, navigationFor, expected) => {
    const navigation = navigationFor();
    const nextState = vi.fn(() => PAYLOAD);
    resetRootStack(navigation, nextState);
    if (expected === undefined) {
      expect(nextState).not.toHaveBeenCalled();
      expect(navigation.dispatched).toEqual([]);
    } else {
      expect(nextState).toHaveBeenCalledOnce();
      expect(nextState).toHaveBeenCalledWith(expected);
      expect(navigation.dispatched).toEqual([
        { type: "RESET", payload: PAYLOAD, target: expected.key },
      ]);
    }
  });
});
