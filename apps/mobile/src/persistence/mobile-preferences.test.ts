import { expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import { vi } from "vite-plus/test";

import { MobileDatabase, MobileDatabaseError } from "./mobile-database";
import { layer, MobilePreferencesStore } from "./mobile-preferences";
import { MobileSecureStorage, MobileSecureStorageError } from "./mobile-secure-storage";

vi.mock("expo-secure-store", () => ({}));

it.effect("keeps a valid Mirror frame rate and drops one the app no longer offers", () => {
  let stored: Option.Option<{ payload: string; updatedAt: number }> = Option.some({
    payload: '{"mirrorFrameRate":60}',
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

  return Effect.gen(function* () {
    const store = yield* MobilePreferencesStore;
    expect(yield* store.load).toEqual({ mirrorFrameRate: 60 });

    yield* store.savePatch({ mirrorFrameRate: 30 });
    expect(JSON.parse(Option.getOrThrow(stored).payload)).toMatchObject({ mirrorFrameRate: 30 });
    expect(yield* store.load).toEqual({ mirrorFrameRate: 30 });

    yield* store.savePatch({ mirrorFrameRate: "90" as never });
    expect(yield* store.load).toEqual({});
  }).pipe(Effect.provide(layer), Effect.provide([database, secure]));
});

it.effect("rejects preference updates before transforming an incomplete snapshot", () => {
  const row = { payload: '{"baseFontSize":21}', updatedAt: 1 };
  const fallback = JSON.stringify({ payload: '{"themeMode":"dark"}', updatedAt: 2 });
  let failedRead: "database" | "fallback" = "database";
  const database = Layer.mock(MobileDatabase, {
    loadPreferencesJson: Effect.suspend(() =>
      failedRead === "database"
        ? Effect.fail(new MobileDatabaseError({ operation: "load-preferences", cause: "offline" }))
        : Effect.succeed(Option.some(row)),
    ),
  });
  const secure = Layer.mock(MobileSecureStorage, {
    getItem: (key) =>
      failedRead === "fallback"
        ? Effect.fail(new MobileSecureStorageError({ operation: "read", key, cause: "offline" }))
        : Effect.succeed(fallback),
  });

  return Effect.gen(function* () {
    const store = yield* MobilePreferencesStore;
    const transform = vi.fn(() => ({ codeWordBreak: true }));
    expect(yield* store.load).toEqual({ themeMode: "dark" });
    expect((yield* Effect.flip(store.update(transform)))._tag).toBe("MobilePreferencesSaveError");
    failedRead = "fallback";
    expect(yield* store.load).toEqual({ baseFontSize: 21 });
    expect((yield* Effect.flip(store.update(transform)))._tag).toBe("MobilePreferencesSaveError");
    expect(transform).not.toHaveBeenCalled();
  }).pipe(Effect.provide(layer), Effect.provide([database, secure]));
});
