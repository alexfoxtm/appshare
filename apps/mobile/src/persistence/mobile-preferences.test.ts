import { expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import { vi } from "vite-plus/test";

import { MobileDatabase, MobileDatabaseError } from "./mobile-database";
import {
  forgetMirrorMacDisplay,
  forgetMirrorMacZoomMode,
  layer,
  MobilePreferencesStore,
  rememberMirrorDisplay,
  rememberMirrorQuality,
  rememberMirrorZoomMode,
  type Preferences,
} from "./mobile-preferences";
import { MobileSecureStorage, MobileSecureStorageError } from "./mobile-secure-storage";

vi.mock("expo-secure-store", () => ({}));

it.effect("keeps Mirror preferences independently and drops unsupported choices", () => {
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

    yield* store.savePatch({ mirrorMaxStreamLongEdge: 1920 });
    expect(yield* store.load).toEqual({ mirrorFrameRate: 30, mirrorMaxStreamLongEdge: 1920 });

    yield* store.savePatch({ mirrorFrameRate: "90" as never, mirrorMaxStreamLongEdge: 0 });
    expect(yield* store.load).toEqual({ mirrorMaxStreamLongEdge: 0 });

    yield* store.savePatch({ mirrorGatherOnMatch: false });
    expect(yield* store.load).toEqual({ mirrorMaxStreamLongEdge: 0, mirrorGatherOnMatch: false });

    yield* store.savePatch({ mirrorKeyboardAutomatically: false });
    expect(yield* store.load).toEqual({
      mirrorMaxStreamLongEdge: 0,
      mirrorGatherOnMatch: false,
      mirrorKeyboardAutomatically: false,
    });

    yield* store.savePatch({
      mirrorMaxStreamLongEdge: 1440 as never,
      mirrorGatherOnMatch: "false" as never,
      mirrorKeyboardAutomatically: "off" as never,
    });
    expect(yield* store.load).toEqual({});
  }).pipe(Effect.provide(layer), Effect.provide([database, secure]));
});

it.effect("keeps a valid Android navigation style and drops one the app no longer offers", () => {
  let stored: Option.Option<{ payload: string; updatedAt: number }> = Option.some({
    payload: '{"androidNavigationStyle":"one-ui"}',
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
    expect(yield* store.load).toEqual({ androidNavigationStyle: "one-ui" });

    yield* store.savePatch({ androidNavigationStyle: "material" });
    expect(JSON.parse(Option.getOrThrow(stored).payload)).toMatchObject({
      androidNavigationStyle: "material",
    });
    expect(yield* store.load).toEqual({ androidNavigationStyle: "material" });

    yield* store.savePatch({ androidNavigationStyle: "windows" as never });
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
        : Effect.succeedSome(row),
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

it("remembers one Mac display, keeps the others and forgets on removal", () => {
  expect(rememberMirrorDisplay({}, "mac-a", "d1")).toEqual({
    mirrorLastDisplayByMac: { "mac-a": "d1" },
  });
  // Same pick twice saves nothing.
  expect(
    rememberMirrorDisplay({ mirrorLastDisplayByMac: { "mac-a": "d1" } }, "mac-a", "d1"),
  ).toEqual({});
  // A new pick replaces only its own Mac.
  expect(
    rememberMirrorDisplay({ mirrorLastDisplayByMac: { "mac-a": "d1" } }, "mac-a", "d2"),
  ).toEqual({ mirrorLastDisplayByMac: { "mac-a": "d2" } });
  expect(
    rememberMirrorDisplay({ mirrorLastDisplayByMac: { "mac-a": "d1" } }, "mac-b", "d9"),
  ).toEqual({ mirrorLastDisplayByMac: { "mac-a": "d1", "mac-b": "d9" } });
  // Empty identities never persist.
  expect(rememberMirrorDisplay({}, "", "d1")).toEqual({});
  expect(rememberMirrorDisplay({}, "mac-a", "")).toEqual({});

  // Forgetting drops only the removed Mac.
  expect(
    forgetMirrorMacDisplay({ mirrorLastDisplayByMac: { "mac-a": "d1", "mac-b": "d9" } }, "mac-a"),
  ).toEqual({ mirrorLastDisplayByMac: { "mac-b": "d9" } });
  expect(forgetMirrorMacDisplay({ mirrorLastDisplayByMac: { "mac-a": "d1" } }, "mac-a")).toEqual({
    mirrorLastDisplayByMac: {},
  });
  expect(forgetMirrorMacDisplay({}, "mac-a")).toEqual({});
  expect(forgetMirrorMacDisplay({ mirrorLastDisplayByMac: { "mac-b": "d9" } }, "mac-a")).toEqual(
    {},
  );
});

it.effect("sanitizes the remembered display map on load", () => {
  const row = {
    payload: JSON.stringify({
      mirrorLastDisplayByMac: {
        "mac-a": "d1",
        "mac-b": 42,
        "": "d2",
        "mac-c": "",
        "mac-d": "d4",
      },
      mirrorZoomModeByMac: {
        "mac-a": "fill",
        "mac-b": "cover",
        "": "fit",
        "mac-c": 1,
        "mac-d": "fit",
      },
      themeMode: "dark",
    }),
    updatedAt: 1,
  };
  const database = Layer.mock(MobileDatabase, {
    loadPreferencesJson: Effect.succeedSome(row),
  });
  const secure = Layer.mock(MobileSecureStorage, {
    getItem: () => Effect.succeed(null),
  });

  return Effect.gen(function* () {
    const store = yield* MobilePreferencesStore;
    expect(yield* store.load).toEqual({
      themeMode: "dark",
      mirrorLastDisplayByMac: { "mac-a": "d1", "mac-d": "d4" },
      mirrorZoomModeByMac: { "mac-a": "fill", "mac-d": "fit" },
    });
  }).pipe(Effect.provide(layer), Effect.provide([database, secure]));
});

it("remembers one Mac's Fit or Fill and keeps the others", () => {
  expect(rememberMirrorZoomMode({}, "mac-a", "fill")).toEqual({
    mirrorZoomModeByMac: { "mac-a": "fill" },
  });
  // The same pick twice saves nothing.
  expect(
    rememberMirrorZoomMode({ mirrorZoomModeByMac: { "mac-a": "fill" } }, "mac-a", "fill"),
  ).toEqual({});
  expect(
    rememberMirrorZoomMode({ mirrorZoomModeByMac: { "mac-a": "fill" } }, "mac-a", "fit"),
  ).toEqual({ mirrorZoomModeByMac: { "mac-a": "fit" } });
  expect(
    rememberMirrorZoomMode({ mirrorZoomModeByMac: { "mac-a": "fill" } }, "mac-b", "fit"),
  ).toEqual({ mirrorZoomModeByMac: { "mac-a": "fill", "mac-b": "fit" } });
  // An empty identity never persists.
  expect(rememberMirrorZoomMode({}, "", "fill")).toEqual({});
});

const forgetZoomCases: ReadonlyArray<{
  readonly name: string;
  readonly preferences: Preferences;
  readonly macId: string;
  readonly expected: Partial<Preferences>;
}> = [
  {
    name: "removes only that Mac and keeps the others",
    preferences: { mirrorZoomModeByMac: { "mac-a": "fill", "mac-b": "fit" } },
    macId: "mac-a",
    expected: { mirrorZoomModeByMac: { "mac-b": "fit" } },
  },
  {
    name: "drops the last entry to an empty map",
    preferences: { mirrorZoomModeByMac: { "mac-a": "fill" } },
    macId: "mac-a",
    expected: { mirrorZoomModeByMac: {} },
  },
  {
    name: "saves nothing for an unknown Mac",
    preferences: { mirrorZoomModeByMac: { "mac-b": "fit" } },
    macId: "mac-a",
    expected: {},
  },
  {
    name: "saves nothing when no mode was remembered",
    preferences: {},
    macId: "mac-a",
    expected: {},
  },
];

it.each(forgetZoomCases)("forgetMirrorMacZoomMode $name", ({ preferences, macId, expected }) => {
  expect(forgetMirrorMacZoomMode(preferences, macId)).toEqual(expected);
});

it.effect("persists a remembered display and forgets it when the Mac is removed", () => {
  let stored: { payload: string; updatedAt: number } | null = null;
  const database = Layer.mock(MobileDatabase, {
    loadPreferencesJson: Effect.suspend(() =>
      stored === null ? Effect.succeedNone : Effect.succeedSome(stored),
    ),
    savePreferencesJson: (payload: string, updatedAt: number) =>
      Effect.sync(() => {
        stored = { payload, updatedAt };
      }),
  });
  const secure = Layer.mock(MobileSecureStorage, {
    getItem: () => Effect.succeed(null),
    removeItem: () => Effect.void,
  });

  return Effect.gen(function* () {
    const store = yield* MobilePreferencesStore;
    expect(yield* store.load).toEqual({});
    yield* store.update((current) => rememberMirrorDisplay(current, "mac-a", "d1"));
    expect(yield* store.load).toEqual({ mirrorLastDisplayByMac: { "mac-a": "d1" } });
    // The pairing is removed: the remembered display goes with it.
    yield* store.update((current) => forgetMirrorMacDisplay(current, "mac-a"));
    expect(yield* store.load).toEqual({});
  }).pipe(Effect.provide(layer), Effect.provide([database, secure]));
});

it("remembers one quality row per Mac and forgets it on Auto", () => {
  expect(rememberMirrorQuality({}, "mac-a", "maxFPS", 120)).toEqual({
    mirrorQualityByMac: { "mac-a": { maxFPS: 120 } },
  });
  expect(
    rememberMirrorQuality(
      { mirrorQualityByMac: { "mac-a": { maxFPS: 120 } } },
      "mac-a",
      "captureScale",
      1,
    ),
  ).toEqual({ mirrorQualityByMac: { "mac-a": { maxFPS: 120, captureScale: 1 } } });
  // Auto drops only its row; a refused or unchanged pick saves nothing.
  expect(
    rememberMirrorQuality(
      { mirrorQualityByMac: { "mac-a": { maxFPS: 120 } } },
      "mac-a",
      "maxFPS",
      null,
    ),
  ).toEqual({ mirrorQualityByMac: {} });
  expect(
    rememberMirrorQuality(
      { mirrorQualityByMac: { "mac-a": { maxFPS: 120 } } },
      "mac-a",
      "maxFPS",
      120,
    ),
  ).toEqual({});
});

it.effect("persists a remembered quality row across a reload", () => {
  let stored: { payload: string; updatedAt: number } | null = null;
  const database = Layer.mock(MobileDatabase, {
    loadPreferencesJson: Effect.suspend(() =>
      stored === null ? Effect.succeedNone : Effect.succeedSome(stored),
    ),
    savePreferencesJson: (payload: string, updatedAt: number) =>
      Effect.sync(() => {
        stored = { payload, updatedAt };
      }),
  });
  const secure = Layer.mock(MobileSecureStorage, {
    getItem: () => Effect.succeed(null),
    removeItem: () => Effect.void,
  });

  return Effect.gen(function* () {
    const store = yield* MobilePreferencesStore;
    expect(yield* store.load).toEqual({});
    yield* store.update((current) => rememberMirrorQuality(current, "mac-a", "maxFPS", 120));
    // A later load reads it back: the round trip keeps the row.
    expect(yield* store.load).toEqual({ mirrorQualityByMac: { "mac-a": { maxFPS: 120 } } });
    yield* store.update((current) => rememberMirrorQuality(current, "mac-a", "maxFPS", null));
    expect(yield* store.load).toEqual({});
  }).pipe(Effect.provide(layer), Effect.provide([database, secure]));
});
