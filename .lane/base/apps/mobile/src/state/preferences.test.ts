import { expect, it } from "@effect/vitest";
import { awaitAtomResult } from "@t3tools/client-runtime/state/runtime";
import * as Deferred from "effect/Deferred";
import * as Effect from "effect/Effect";
import * as Fiber from "effect/Fiber";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import { Atom, AtomRegistry } from "effect/reactivity";
import { vi } from "vite-plus/test";

import { MobileDatabase, MobileDatabaseError } from "../persistence/mobile-database";
import {
  forgetMirrorMacMemory,
  layer as mobilePreferencesLayer,
  rememberMirrorQuality,
  type Preferences,
} from "../persistence/mobile-preferences";
import {
  MobileSecureStorage,
  MobileSecureStorageError,
} from "../persistence/mobile-secure-storage";
import { createMobilePreferencesState } from "./preferences";

vi.mock("expo-secure-store", () => ({}));

// The module under test builds its own runtime; the app-wide one would drag in every native service.
vi.mock("../lib/runtime", async () => {
  const Layer = await import("effect/Layer");
  return { layer: Layer.empty };
});

const mobilePreferences = (stored: Preferences = {}) =>
  Effect.gen(function* () {
    let storedPreferences: Option.Option<{ payload: string; updatedAt: number }> = Option.some({
      payload: JSON.stringify(stored),
      updatedAt: 1,
    });
    let remainingFailures = 0;
    let readsFailing = false;
    let gate = yield* Deferred.make<void>();
    yield* Deferred.succeed(gate, undefined);

    const database = Layer.mock(MobileDatabase, {
      loadPreferencesJson: Effect.suspend(() =>
        readsFailing
          ? Effect.fail(
              new MobileDatabaseError({ operation: "load-preferences", cause: "offline" }),
            )
          : Option.isSome(storedPreferences)
            ? Effect.succeedSome(storedPreferences.value)
            : Effect.succeedNone,
      ),
      savePreferencesJson: (payload: string, updatedAt: number) =>
        Effect.suspend(() => {
          const held = gate;
          const fails = remainingFailures > 0;
          if (fails) remainingFailures -= 1;
          return Deferred.await(held).pipe(
            Effect.andThen(
              fails
                ? Effect.fail(
                    new MobileDatabaseError({ operation: "save-preferences", cause: "offline" }),
                  )
                : Effect.sync(() => {
                    storedPreferences = Option.some({ payload, updatedAt });
                  }),
            ),
          );
        }),
    });
    // A failed database write falls back to secure storage; failing it keeps the write failed.
    const secure = Layer.mock(MobileSecureStorage, {
      getItem: (key) =>
        readsFailing
          ? Effect.fail(new MobileSecureStorageError({ operation: "read", key, cause: "offline" }))
          : Effect.succeed(null),
      setItem: (key) =>
        Effect.fail(new MobileSecureStorageError({ operation: "write", key, cause: "offline" })),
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

    return {
      state,
      registry,
      failReads: () => Effect.sync(() => void (readsFailing = true)),
      allowReads: () => Effect.sync(() => void (readsFailing = false)),
      failNextWrites: (count: number) => Effect.sync(() => void (remainingFailures = count)),
      holdWrites: () =>
        Effect.flatMap(Deferred.make<void>(), (next) =>
          Effect.sync(() => {
            gate = next;
          }),
        ),
      releaseWrites: () => Deferred.succeed(gate, undefined),
      stored: () =>
        Option.isSome(storedPreferences)
          ? (JSON.parse(storedPreferences.value.payload) as Preferences)
          : null,
      // Simulates a store that answers a later read with an older snapshot.
      rewindStoredTo: (preferences: Preferences) =>
        Effect.sync(() => {
          storedPreferences = Option.some({
            payload: JSON.stringify(preferences),
            updatedAt: 1,
          });
        }),
    };
  });

it.effect("a cleared quality pick stays cleared after the next preferences save", () =>
  Effect.gen(function* () {
    const harness = yield* mobilePreferences({
      mirrorQualityByMac: { "mac-a": { maxFPS: 120 } },
      themeMode: "light",
    });
    const { state, registry } = harness;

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

it.effect("a failed save keeps the stored preferences and a retry writes it", () =>
  Effect.gen(function* () {
    const harness = yield* mobilePreferences({ themeMode: "light", baseFontSize: 14 });
    const { state, registry } = harness;
    yield* harness.failNextWrites(1);

    expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({
      themeMode: "light",
      baseFontSize: 14,
    });

    expect(
      (yield* Effect.result(state.savePreferences.run(registry, { themeMode: "dark" })))._tag,
    ).toBe("Failure");
    // The unsaved value is gone from the screen, and the stored one is untouched.
    expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({
      themeMode: "light",
      baseFontSize: 14,
    });
    const failedState = registry.get(state.saveStateAtom);
    expect(failedState).toMatchObject({ status: "failed", canRetry: true });
    expect(failedState.error?._tag).toBe("MobilePreferencesSaveError");

    expect(yield* state.retryPreferences.run(registry, undefined)).toEqual({
      themeMode: "dark",
      baseFontSize: 14,
    });
    expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({
      themeMode: "dark",
      baseFontSize: 14,
    });
    expect(registry.get(state.saveStateAtom)).toEqual({
      status: "idle",
      error: null,
      canRetry: false,
    });
    // The retry merges into the stored snapshot; it does not replace it.
    expect(harness.stored()).toEqual({ themeMode: "dark", baseFontSize: 14 });

    // A newer save for the same key retires the failed one.
    yield* harness.failNextWrites(1);
    expect(
      (yield* Effect.result(state.savePreferences.run(registry, { themeMode: "system" })))._tag,
    ).toBe("Failure");
    expect(
      (yield* Effect.result(state.savePreferences.run(registry, { themeMode: "light" })))._tag,
    ).toBe("Success");
    expect(yield* state.retryPreferences.run(registry, undefined)).toBeNull();
    expect(harness.stored()).toEqual({ themeMode: "light", baseFontSize: 14 });

    const offline = yield* mobilePreferences({
      mirrorQualityByMac: { "mac-a": { captureScale: 2 }, "mac-b": { maxFPS: 60 } },
      mirrorLastDisplayByMac: { "mac-a": "display-1" },
    });
    yield* offline.failReads();
    expect(
      (yield* Effect.result(awaitAtomResult(offline.registry, offline.state.preferencesAtom)))._tag,
    ).toBe("Failure");
    expect(
      (yield* Effect.result(
        offline.state.savePreferences.run(offline.registry, {
          transform: (current) => rememberMirrorQuality(current, "mac-a", "maxFPS", 120),
        }),
      ))._tag,
    ).toBe("Failure");
    yield* offline.allowReads();
    yield* offline.state.retryPreferences.run(offline.registry, undefined);
    expect(offline.stored()).toEqual({
      mirrorQualityByMac: { "mac-a": { captureScale: 2, maxFPS: 120 }, "mac-b": { maxFPS: 60 } },
      mirrorLastDisplayByMac: { "mac-a": "display-1" },
    });

    // A later save for another row of the same Mac does not retire the failed Auto,
    // and the retry only drops that row instead of replaying the newer pick.
    const mirror = yield* mobilePreferences({
      mirrorQualityByMac: { "mac-a": { maxFPS: 120 } },
    });
    yield* mirror.failNextWrites(1);
    expect(
      (yield* Effect.result(
        mirror.state.savePreferences.run(mirror.registry, {
          transform: (current) => rememberMirrorQuality(current, "mac-a", "maxFPS", null),
        }),
      ))._tag,
    ).toBe("Failure");
    expect(
      (yield* Effect.result(
        mirror.state.savePreferences.run(mirror.registry, {
          transform: (current) => rememberMirrorQuality(current, "mac-a", "captureScale", 2),
        }),
      ))._tag,
    ).toBe("Success");
    expect(mirror.registry.get(mirror.state.saveStateAtom)).toMatchObject({
      status: "failed",
      canRetry: true,
    });
    expect(yield* mirror.state.retryPreferences.run(mirror.registry, undefined)).toEqual({
      mirrorQualityByMac: { "mac-a": { captureScale: 2 } },
    });
    expect(mirror.stored()).toEqual({ mirrorQualityByMac: { "mac-a": { captureScale: 2 } } });
  }),
);

it.effect("a save that changes nothing retires the failed retry", () =>
  Effect.gen(function* () {
    const harness = yield* mobilePreferences({});
    const { state, registry } = harness;
    const save120 = () =>
      Effect.result(
        state.savePreferences.run(registry, {
          transform: (current) => rememberMirrorQuality(current, "mac-a", "maxFPS", 120),
        }),
      );

    // Forgetting the Mac must also forget the 120 the failed save still holds.
    yield* harness.failNextWrites(1);
    expect((yield* save120())._tag).toBe("Failure");
    expect(
      (yield* Effect.result(
        state.savePreferences.run(registry, {
          transform: (current) => forgetMirrorMacMemory(current, "mac-a"),
        }),
      ))._tag,
    ).toBe("Success");
    expect(registry.get(state.saveStateAtom).status).toBe("idle");
    expect(yield* state.retryPreferences.run(registry, undefined)).toBeNull();

    // Picking the Auto the screen shows again is the same no-op save.
    yield* harness.failNextWrites(1);
    expect((yield* save120())._tag).toBe("Failure");
    expect(
      (yield* Effect.result(
        state.savePreferences.run(registry, {
          transform: (current) => rememberMirrorQuality(current, "mac-a", "maxFPS", null),
        }),
      ))._tag,
    ).toBe("Success");
    expect(yield* state.retryPreferences.run(registry, undefined)).toBeNull();
    expect(harness.stored()).toEqual({});

    // A newer save still in flight already owns the key.
    yield* harness.failNextWrites(1);
    expect((yield* save120())._tag).toBe("Failure");
    yield* harness.holdWrites();
    const newer = yield* Effect.forkChild(
      Effect.result(
        state.savePreferences.run(registry, {
          transform: (current) => rememberMirrorQuality(current, "mac-a", "maxFPS", 60),
        }),
      ),
    );
    yield* Effect.yieldNow;
    expect(yield* state.retryPreferences.run(registry, undefined)).toBeNull();
    yield* harness.releaseWrites();
    expect((yield* Fiber.join(newer))._tag).toBe("Success");
    expect(harness.stored()).toEqual({ mirrorQualityByMac: { "mac-a": { maxFPS: 60 } } });

    // A failed removal cleanup for one Mac survives a save for another Mac.
    for (const offline of [false, true]) {
      const removal = yield* mobilePreferences({
        mirrorQualityByMac: { "mac-a": { maxFPS: 120 } },
        mirrorLastDisplayByMac: { "mac-a": "display-1" },
      });
      if (offline) {
        yield* removal.failReads();
        expect(
          (yield* Effect.result(awaitAtomResult(removal.registry, removal.state.preferencesAtom)))
            ._tag,
        ).toBe("Failure");
      } else {
        yield* removal.failNextWrites(1);
      }
      expect(
        (yield* Effect.result(
          removal.state.savePreferences.run(removal.registry, {
            transform: (current) => forgetMirrorMacMemory(current, "mac-a"),
          }),
        ))._tag,
      ).toBe("Failure");
      yield* removal.allowReads();
      expect(
        (yield* Effect.result(
          removal.state.savePreferences.run(removal.registry, {
            transform: (current) => rememberMirrorQuality(current, "mac-b", "maxFPS", 60),
          }),
        ))._tag,
      ).toBe("Success");
      expect(removal.registry.get(removal.state.saveStateAtom)).toMatchObject({ status: "failed" });
      yield* removal.state.retryPreferences.run(removal.registry, undefined);
      expect(removal.stored()).toEqual({
        mirrorQualityByMac: { "mac-b": { maxFPS: 60 } },
        mirrorLastDisplayByMac: {},
      });
    }
  }),
);

it.effect("a failed initial read is reported and can be retried", () =>
  Effect.gen(function* () {
    const harness = yield* mobilePreferences({ themeMode: "light", baseFontSize: 14 });
    const { state, registry } = harness;
    yield* harness.failReads();

    const result = yield* Effect.result(awaitAtomResult(registry, state.preferencesAtom));
    expect(result._tag).toBe("Failure");
    if (result._tag === "Failure") {
      expect(result.failure._tag).toBe("MobilePreferencesLoadError");
    }
    // The old path turned this into a successful `{}`, indistinguishable from "nothing stored".
    expect(registry.get(state.loadStateAtom)).toMatchObject({
      status: "failed",
      canRetry: true,
    });
    expect(registry.get(state.loadStateAtom).error?._tag).toBe("MobilePreferencesLoadError");
    yield* harness.allowReads();

    expect(yield* state.retryPreferencesLoad.run(registry, undefined)).toEqual({
      themeMode: "light",
      baseFontSize: 14,
    });
    expect(registry.get(state.loadStateAtom)).toEqual({
      status: "idle",
      error: null,
      canRetry: false,
    });
    expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({
      themeMode: "light",
      baseFontSize: 14,
    });
  }),
);

it.effect("a newer write survives the failed read and a later retry", () =>
  Effect.gen(function* () {
    const harness = yield* mobilePreferences({ themeMode: "light", baseFontSize: 14 });
    const { state, registry } = harness;
    yield* harness.failReads();
    expect((yield* Effect.result(awaitAtomResult(registry, state.preferencesAtom)))._tag).toBe(
      "Failure",
    );

    yield* harness.allowReads();
    // A save reads the stored snapshot itself, so it still lands while the atom is failed.
    expect(yield* state.savePreferences.run(registry, { themeMode: "dark" })).toEqual({
      themeMode: "dark",
      baseFontSize: 14,
    });
    // The confirmed write replaces the failed read instead of staying behind it.
    expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({
      themeMode: "dark",
      baseFontSize: 14,
    });

    expect(yield* state.retryPreferencesLoad.run(registry, undefined)).toEqual({
      themeMode: "dark",
      baseFontSize: 14,
    });
    expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({
      themeMode: "dark",
      baseFontSize: 14,
    });
    expect(harness.stored()).toEqual({ themeMode: "dark", baseFontSize: 14 });

    {
      const harness = yield* mobilePreferences({ themeMode: "light", baseFontSize: 14 });
      const { state, registry } = harness;
      yield* harness.failReads();
      expect((yield* Effect.result(awaitAtomResult(registry, state.preferencesAtom)))._tag).toBe(
        "Failure",
      );
      yield* harness.allowReads();

      yield* state.savePreferences.run(registry, { themeMode: "dark" });
      yield* harness.rewindStoredTo({ themeMode: "light", baseFontSize: 14 });

      // The retry answers with the older snapshot...
      expect(yield* state.retryPreferencesLoad.run(registry, undefined)).toEqual({
        themeMode: "light",
        baseFontSize: 14,
      });
      // ...but the confirmed write stays on screen.
      expect(yield* awaitAtomResult(registry, state.preferencesAtom)).toEqual({
        themeMode: "dark",
        baseFontSize: 14,
      });
    }
  }),
);
