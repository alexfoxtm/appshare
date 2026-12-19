import { EnvironmentQueryStore } from "@t3tools/client-runtime/state/query-persistence";
import { EnvironmentId } from "@t3tools/contracts";
import { describe, expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import * as Logger from "effect/Logger";
import * as Option from "effect/Option";

import * as MobileDatabase from "../persistence/mobile-database";
import { layer } from "./pull-request-cache-store";

const ENVIRONMENT_ID = EnvironmentId.make("environment-1");
const KEY = "pr:42";
const CACHE_KEY = `v1:${KEY}`;

interface LoadCall {
  readonly environmentId: EnvironmentId;
  readonly kind: MobileDatabase.ClientCacheKind;
  readonly cacheKey: string;
}

interface SaveCall extends LoadCall {
  readonly schemaVersion: number;
  readonly payload: string;
}

function cacheId(
  environmentId: EnvironmentId,
  kind: MobileDatabase.ClientCacheKind,
  cacheKey: string,
) {
  return `${environmentId}:${kind}:${cacheKey}`;
}

function makeDatabase(options?: { readonly failLoad?: boolean; readonly failSave?: boolean }) {
  const values = new Map<string, string>();
  const loads: Array<LoadCall> = [];
  const saves: Array<SaveCall> = [];
  const database = MobileDatabase.MobileDatabase.of({
    loadCache: (environmentId, kind, cacheKey) => {
      loads.push({ environmentId, kind, cacheKey });
      return options?.failLoad
        ? Effect.fail(
            new MobileDatabase.MobileDatabaseError({
              operation: "load-cache",
              cause: new Error("load failed"),
            }),
          )
        : Effect.succeed(
            Option.fromUndefinedOr(values.get(cacheId(environmentId, kind, cacheKey))),
          );
    },
    listCache: () => Effect.succeed([]),
    saveCache: (environmentId, kind, cacheKey, schemaVersion, payload) => {
      saves.push({ environmentId, kind, cacheKey, schemaVersion, payload });
      return options?.failSave
        ? Effect.fail(
            new MobileDatabase.MobileDatabaseError({
              operation: "save-cache",
              cause: new Error("save failed"),
            }),
          )
        : Effect.sync(() => {
            values.set(cacheId(environmentId, kind, cacheKey), payload);
          });
    },
    removeCache: () => Effect.void,
    clearCacheKind: () => Effect.void,
    clearEnvironmentCache: () => Effect.void,
    clearAllCaches: Effect.void,
    inspectCaches: Effect.succeed([]),
    loadPreferencesJson: Effect.succeedNone,
    savePreferencesJson: () => Effect.void,
  });
  return { database, loads, saves, values };
}

function loadStore(database: MobileDatabase.MobileDatabase["Service"]) {
  return Effect.gen(function* () {
    const store = yield* EnvironmentQueryStore;
    if (store === null) return yield* Effect.die("EnvironmentQueryStore was not provided.");
    return store;
  }).pipe(
    Effect.provide(
      layer.pipe(Layer.provide(Layer.succeed(MobileDatabase.MobileDatabase, database))),
    ),
  );
}

function captureLogs() {
  const logs: Array<unknown> = [];
  const logger = Logger.layer(
    [
      Logger.make(({ message }) => {
        logs.push(message);
      }),
    ],
    { mergeWithExisting: false },
  );
  return { logs, logger };
}

describe("mobile pull-request cache store", () => {
  it.effect("loads kind pull-request under the v1 key for the environment", () =>
    Effect.gen(function* () {
      const memory = makeDatabase();
      memory.values.set(cacheId(ENVIRONMENT_ID, "pull-request", CACHE_KEY), "cached payload");
      const store = yield* loadStore(memory.database);

      expect(yield* store.load(ENVIRONMENT_ID, KEY)).toEqual(Option.some("cached payload"));
      expect(memory.loads).toEqual([
        { environmentId: ENVIRONMENT_ID, kind: "pull-request", cacheKey: CACHE_KEY },
      ]);
    }),
  );

  it.effect("load turns a database failure into None", () =>
    Effect.gen(function* () {
      const memory = makeDatabase({ failLoad: true });
      const store = yield* loadStore(memory.database);

      expect(yield* store.load(ENVIRONMENT_ID, KEY)).toEqual(Option.none());
      expect(memory.loads).toHaveLength(1);
    }),
  );

  it.effect("saves kind pull-request under the v1 key with schema version 1", () =>
    Effect.gen(function* () {
      const memory = makeDatabase();
      const store = yield* loadStore(memory.database);

      yield* store.save(ENVIRONMENT_ID, KEY, "payload to cache");

      expect(memory.saves).toEqual([
        {
          environmentId: ENVIRONMENT_ID,
          kind: "pull-request",
          cacheKey: CACHE_KEY,
          schemaVersion: 1,
          payload: "payload to cache",
        },
      ]);
      expect(memory.values.get(cacheId(ENVIRONMENT_ID, "pull-request", CACHE_KEY))).toBe(
        "payload to cache",
      );
    }),
  );

  it.effect("save swallows a database failure and logs the offline-query warning", () => {
    const { logs, logger } = captureLogs();
    return Effect.gen(function* () {
      const memory = makeDatabase({ failSave: true });
      const store = yield* loadStore(memory.database);

      yield* store.save(ENVIRONMENT_ID, KEY, "payload to cache");

      expect(memory.saves).toHaveLength(1);
      expect(logs).toContainEqual(["Offline query database save failed"]);
    }).pipe(Effect.provide(logger));
  });

  it.effect("provides exactly load and save", () =>
    Effect.gen(function* () {
      const memory = makeDatabase();
      const store = yield* loadStore(memory.database);

      expect(Object.keys(store).sort()).toEqual(["load", "save"]);
    }),
  );
});
