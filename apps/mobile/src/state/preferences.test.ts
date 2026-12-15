import { expect, it } from "@effect/vitest";
import { awaitAtomResult } from "@t3tools/client-runtime/state/runtime";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import { Atom, AtomRegistry } from "effect/reactivity";
import { vi } from "vite-plus/test";

import { MobileDatabase } from "../persistence/mobile-database";
import {
  layer as mobilePreferencesLayer,
  rememberMirrorQuality,
} from "../persistence/mobile-preferences";
import { MobileSecureStorage } from "../persistence/mobile-secure-storage";
import { createMobilePreferencesState } from "./preferences";

vi.mock("expo-secure-store", () => ({}));

// The module under test builds its own runtime; the app-wide one would drag in every native service.
vi.mock("../lib/runtime", async () => {
  const Layer = await import("effect/Layer");
  return { layer: Layer.empty };
});

it.effect("a cleared quality pick stays cleared after the next preferences save", () =>
  Effect.gen(function* () {
    let stored: Option.Option<{ payload: string; updatedAt: number }> = Option.some({
      payload: JSON.stringify({
        mirrorQualityByMac: { "mac-a": { maxFPS: 120 } },
        themeMode: "light",
      }),
      updatedAt: 1,
    });
    const database = Layer.mock(MobileDatabase, {
      loadPreferencesJson: Effect.suspend(() =>
        Option.isSome(stored) ? Effect.succeedSome(stored.value) : Effect.succeedNone,
      ),
      savePreferencesJson: (payload: string, updatedAt: number) =>
        Effect.sync(() => {
          stored = Option.some({ payload, updatedAt });
        }),
    });
    const secure = Layer.mock(MobileSecureStorage, {
      getItem: () => Effect.succeed(null),
      setItem: () => Effect.void,
      removeItem: () => Effect.void,
    });
    const runtime = Atom.runtime(
      mobilePreferencesLayer.pipe(Layer.provide(Layer.mergeAll(database, secure))),
    );
    const state = createMobilePreferencesState(runtime);
    const registry = yield* Effect.acquireRelease(
      Effect.sync(() => AtomRegistry.make()),
      (registry) => Effect.sync(() => registry.dispose()),
    );

    expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({
      mirrorQualityByMac: { "mac-a": { maxFPS: 120 } },
      themeMode: "light",
    });

    // Auto on the last quality row saves an empty map, which the store drops on the next load.
    yield* state.savePreferences.run(registry, {
      transform: (current) => rememberMirrorQuality(current, "mac-a", "maxFPS", null),
    });
    expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({
      mirrorQualityByMac: {},
      themeMode: "light",
    });

    // An unrelated Settings save must not resurrect the map hydrated at startup.
    yield* state.savePreferences.run(registry, { themeMode: "dark" });
    expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({ themeMode: "dark" });
  }),
);
