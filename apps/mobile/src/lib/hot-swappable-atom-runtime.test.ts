import * as Context from "effect/Context";
import * as Layer from "effect/Layer";
import { Atom, AtomRegistry, Reactivity } from "effect/reactivity";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { hotSwappableAtomRuntime, type AcceptingHotModule } from "./hot-swappable-atom-runtime";

const hotAtomRuntimesKey = Symbol.for("t3.mobile.hot-atom-runtimes");

interface HotAtomRuntimeEntry {
  readonly layerAtom: Atom.Writable<
    Layer.Layer<unknown, never, AtomRegistry.AtomRegistry | Reactivity.Reactivity>
  >;
  readonly runtime: Atom.AtomRuntime<unknown, never>;
}

type HotAtomRuntimeGlobal = typeof globalThis & {
  [hotAtomRuntimesKey]?: Map<string, HotAtomRuntimeEntry>;
};

const hotAtomRuntimes = (): Map<string, HotAtomRuntimeEntry> | undefined =>
  (globalThis as HotAtomRuntimeGlobal)[hotAtomRuntimesKey];

const TestValue = Context.Service<{ readonly value: number }>("HotSwappableAtomRuntimeTestValue");

const layerWith = (value: number) => Layer.succeed(TestValue, { value });

let idCounter = 0;
const registries: Array<AtomRegistry.AtomRegistry> = [];
const createdIds: Array<string> = [];

const setup = () => {
  const id = `test.711.${idCounter++}`;
  const registry = AtomRegistry.make();
  createdIds.push(id);
  registries.push(registry);
  return { id, registry };
};

afterEach(() => {
  vi.unstubAllGlobals();
  const runtimes = hotAtomRuntimes();
  for (const id of createdIds) runtimes?.delete(id);
  createdIds.length = 0;
  for (const registry of registries) registry.dispose();
  registries.length = 0;
});

interface RuntimeCase {
  readonly name: string;
  readonly run: () => void;
}

const runtimeCases: ReadonlyArray<RuntimeCase> = [
  {
    name: "a missing hot module returns Atom.runtime(layer) and does not touch the HMR map",
    run: () => {
      vi.stubGlobal("__DEV__", true);
      const { id, registry } = setup();
      const layer = layerWith(1);

      const runtime = hotSwappableAtomRuntime({
        id,
        hotModule: undefined,
        registry,
        layer,
      });

      expect(registry.get(runtime.layer)).toBe(layer);
      expect(hotAtomRuntimes()?.get(id)).toBeUndefined();
    },
  },
  {
    name: "__DEV__ undefined returns Atom.runtime(layer)",
    run: () => {
      vi.stubGlobal("__DEV__", undefined);
      const { id, registry } = setup();
      const accept = vi.fn<AcceptingHotModule["accept"]>();
      const layer = layerWith(1);

      const runtime = hotSwappableAtomRuntime({
        id,
        hotModule: { accept },
        registry,
        layer,
      });

      expect(registry.get(runtime.layer)).toBe(layer);
      expect(hotAtomRuntimes()?.get(id)).toBeUndefined();
      expect(accept).not.toHaveBeenCalled();
    },
  },
  {
    name: "__DEV__ false returns Atom.runtime(layer)",
    run: () => {
      vi.stubGlobal("__DEV__", false);
      const { id, registry } = setup();
      const accept = vi.fn<AcceptingHotModule["accept"]>();
      const layer = layerWith(1);

      const runtime = hotSwappableAtomRuntime({
        id,
        hotModule: { accept },
        registry,
        layer,
      });

      expect(registry.get(runtime.layer)).toBe(layer);
      expect(hotAtomRuntimes()?.get(id)).toBeUndefined();
      expect(accept).not.toHaveBeenCalled();
    },
  },
  {
    name: "in dev with a hot module, the first call stores an entry and calls accept()",
    run: () => {
      vi.stubGlobal("__DEV__", true);
      const { id, registry } = setup();
      const accept = vi.fn<AcceptingHotModule["accept"]>();
      const layer = layerWith(1);

      const runtime = hotSwappableAtomRuntime({
        id,
        hotModule: { accept },
        registry,
        layer,
      });

      const entry = hotAtomRuntimes()?.get(id);
      expect(entry).toBeDefined();
      expect(entry?.runtime).toBe(runtime);
      expect(registry.get(entry!.layerAtom)).toBe(layer);
      expect(accept).toHaveBeenCalledOnce();
    },
  },
  {
    name: "a second call for the same id returns the same runtime, replaces the layer atom and calls accept() again",
    run: () => {
      vi.stubGlobal("__DEV__", true);
      const { id, registry } = setup();
      const accept = vi.fn<AcceptingHotModule["accept"]>();
      const hotModule = { accept };
      const firstLayer = layerWith(1);
      const secondLayer = layerWith(2);

      const first = hotSwappableAtomRuntime({ id, hotModule, registry, layer: firstLayer });
      const firstEntry = hotAtomRuntimes()?.get(id);
      const second = hotSwappableAtomRuntime({ id, hotModule, registry, layer: secondLayer });

      expect(second).toBe(first);
      expect(hotAtomRuntimes()?.get(id)).toBe(firstEntry);
      expect(registry.get(firstEntry!.layerAtom)).toBe(secondLayer);
      expect(accept).toHaveBeenCalledTimes(2);
    },
  },
  {
    name: "a different id gets a different runtime and entry",
    run: () => {
      vi.stubGlobal("__DEV__", true);
      const first = setup();
      const second = setup();
      const firstRuntime = hotSwappableAtomRuntime({
        id: first.id,
        hotModule: { accept: vi.fn<AcceptingHotModule["accept"]>() },
        registry: first.registry,
        layer: layerWith(1),
      });
      const secondRuntime = hotSwappableAtomRuntime({
        id: second.id,
        hotModule: { accept: vi.fn<AcceptingHotModule["accept"]>() },
        registry: second.registry,
        layer: layerWith(2),
      });

      const firstEntry = hotAtomRuntimes()?.get(first.id);
      const secondEntry = hotAtomRuntimes()?.get(second.id);
      expect(secondRuntime).not.toBe(firstRuntime);
      expect(firstEntry).toBeDefined();
      expect(secondEntry).toBeDefined();
      expect(secondEntry).not.toBe(firstEntry);
    },
  },
  {
    name: "the registry reads the newest layer for a swapped id",
    run: () => {
      vi.stubGlobal("__DEV__", true);
      const { id, registry } = setup();
      const accept = vi.fn<AcceptingHotModule["accept"]>();
      const hotModule = { accept };
      const firstLayer = layerWith(1);
      const secondLayer = layerWith(2);

      const runtime = hotSwappableAtomRuntime({ id, hotModule, registry, layer: firstLayer });
      expect(registry.get(runtime.layer)).toBe(firstLayer);

      hotSwappableAtomRuntime({ id, hotModule, registry, layer: secondLayer });
      expect(registry.get(runtime.layer)).toBe(secondLayer);
    },
  },
];

it.each(runtimeCases)("$name", ({ run }) => {
  run();
});
