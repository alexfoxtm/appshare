import * as NodeModule from "node:module";
import { act, createElement, useContext, type ReactNode } from "react";
import { afterEach, beforeEach, expect, it, vi } from "vite-plus/test";

import { InspectorCloseContext, useInspectorBarSlot } from "./inspector-bar-store";

const { createRoot } = NodeModule.createRequire(import.meta.url)("react-dom/client") as {
  createRoot(container: Element): {
    render(children: ReactNode): void;
    unmount(): void;
  };
};

let root: ReturnType<typeof createRoot>;

async function renderHook<T>(hook: () => T): Promise<{ current: T }> {
  const result = { current: undefined as T };
  function Probe() {
    result.current = hook();
    return null;
  }
  await act(async () => {
    root.render(createElement(Probe));
  });
  return result;
}

beforeEach(() => {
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
  root = createRoot(container as unknown as HTMLElement);
});

afterEach(async () => {
  await act(() => root.unmount());
  vi.unstubAllGlobals();
});

async function mountSlot() {
  const { current } = await renderHook(useInspectorBarSlot);
  return current;
}

it("getSnapshot is undefined before the first set", async () => {
  const { store } = await mountSlot();
  expect(store.getSnapshot()).toBeUndefined();
});

it("set shallow-merges into the previous snapshot", async () => {
  const { store } = await mountSlot();
  store.set({ title: "A", back: false });
  store.set({ back: true, trailing: "B" });
  expect(store.getSnapshot()).toEqual({ title: "A", back: true, trailing: "B" });
});

it("notifies every subscriber once per set", async () => {
  const { store } = await mountSlot();
  const first = vi.fn();
  const second = vi.fn();
  store.subscribe(first);
  store.subscribe(second);

  store.set({ title: "A" });
  store.set({ title: "B" });

  expect(first.mock.calls).toHaveLength(2);
  expect(second.mock.calls).toHaveLength(2);
});

it("unsubscribe stops later notifications", async () => {
  const { store } = await mountSlot();
  const kept = vi.fn();
  const dropped = vi.fn();
  store.subscribe(kept);
  const unsubscribe = store.subscribe(dropped);

  store.set({ title: "A" });
  unsubscribe();
  store.set({ title: "B" });

  expect(dropped.mock.calls).toHaveLength(1);
  expect(kept.mock.calls).toHaveLength(2);
});

it("useInspectorBarSlot keeps byRoute empty and writes every route to its store", async () => {
  const { store, slot } = await mountSlot();
  expect(slot.byRoute.size).toBe(0);

  slot.set("route-a", { title: "A" });
  expect(slot.byRoute.size).toBe(0);
  expect(store.getSnapshot()).toEqual({ title: "A" });

  // A different route key still lands in the same store.
  slot.set("route-b", { back: true });
  expect(store.getSnapshot()).toEqual({ title: "A", back: true });
});

it("InspectorCloseContext defaults to null", async () => {
  const close = await renderHook(() => useContext(InspectorCloseContext));
  expect(close.current).toBeNull();
});
