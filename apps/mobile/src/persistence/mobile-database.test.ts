import { DatabaseSync } from "node:sqlite";

import { expect, it } from "@effect/vitest";
import { EnvironmentId } from "@t3tools/contracts";
import * as Clock from "effect/Clock";
import * as Context from "effect/Context";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import * as Fiber from "effect/Fiber";
import * as Layer from "effect/Layer";
import * as Option from "effect/Option";
import * as Scope from "effect/Scope";
import * as TestClock from "effect/testing/TestClock";
import type { SQLiteDatabase } from "expo-sqlite";
import { vi } from "vite-plus/test";

import { layer, MobileDatabase, MobileDatabaseError } from "./mobile-database";

const openDatabaseAsync = vi.hoisted(() => vi.fn());

vi.mock("expo-sqlite", () => ({ openDatabaseAsync }));

const DAY = 24 * 60 * 60 * 1000;
const MIB = 1024 * 1024;
const ENV_A = EnvironmentId.make("env-a");

type MobileDatabaseService = typeof MobileDatabase.Service;

interface FakeDatabase {
  readonly database: SQLiteDatabase;
  readonly sqlite: DatabaseSync;
  readonly executed: Array<string>;
}

// A real in-memory SQLite behind the expo-sqlite mock: the cache limits, the
// expiry window and the deletes are SQL, so the fake has to run the SQL.
function createFakeDatabase(): FakeDatabase {
  const sqlite = new DatabaseSync(":memory:");
  const executed: Array<string> = [];
  const database = {
    getFirstAsync: async (source: string, ...params: ReadonlyArray<unknown>) =>
      sqlite.prepare(source).get(...(params as never[])) ?? null,
    getAllAsync: async (source: string, ...params: ReadonlyArray<unknown>) =>
      sqlite.prepare(source).all(...(params as never[])),
    runAsync: async (source: string, ...params: ReadonlyArray<unknown>) =>
      sqlite.prepare(source).run(...(params as never[])),
    execAsync: async (source: string) => {
      executed.push(source);
      sqlite.exec(source);
    },
    withExclusiveTransactionAsync: async (task: (transaction: SQLiteDatabase) => Promise<void>) => {
      sqlite.exec("BEGIN IMMEDIATE");
      try {
        await task(database as unknown as SQLiteDatabase);
        sqlite.exec("COMMIT");
      } catch (error) {
        sqlite.exec("ROLLBACK");
        throw error;
      }
    },
    closeAsync: async () => {
      sqlite.close();
    },
  };
  return { database: database as unknown as SQLiteDatabase, sqlite, executed };
}

function cacheCount(fake: FakeDatabase, environmentId?: string): number {
  const row =
    environmentId === undefined
      ? fake.sqlite.prepare("SELECT COUNT(*) AS count FROM client_cache").get()
      : fake.sqlite
          .prepare("SELECT COUNT(*) AS count FROM client_cache WHERE environment_id = ?")
          .get(environmentId);
  return (row as { readonly count: number }).count;
}

function hasCacheRow(fake: FakeDatabase, environmentId: string, cacheKey: string): boolean {
  return (
    fake.sqlite
      .prepare("SELECT 1 AS present FROM client_cache WHERE environment_id = ? AND cache_key = ?")
      .get(environmentId, cacheKey) !== undefined
  );
}

function insertCacheRow(
  fake: FakeDatabase,
  row: {
    readonly environmentId: string;
    readonly kind: string;
    readonly cacheKey: string;
    readonly schemaVersion?: number;
    readonly payload: string;
    readonly updatedAt: number;
  },
): void {
  fake.sqlite
    .prepare(
      `INSERT INTO client_cache
         (environment_id, kind, cache_key, schema_version, payload, updated_at)
       VALUES (?, ?, ?, ?, ?, ?)`,
    )
    .run(
      row.environmentId,
      row.kind,
      row.cacheKey,
      row.schemaVersion ?? 1,
      row.payload,
      row.updatedAt,
    );
}

const withDatabase = <A, E>(
  run: (service: MobileDatabaseService, fake: FakeDatabase) => Effect.Effect<A, E>,
  prepare?: (fake: FakeDatabase) => void,
): Effect.Effect<A, E> =>
  Effect.gen(function* () {
    const fake = createFakeDatabase();
    prepare?.(fake);
    openDatabaseAsync.mockResolvedValueOnce(fake.database);
    return yield* Effect.gen(function* () {
      const service = yield* MobileDatabase;
      return yield* run(service, fake);
    }).pipe(Effect.provide(layer));
  });

it.effect("fails with the open operation when SQLite cannot open", () => {
  openDatabaseAsync.mockRejectedValueOnce(new Error("cannot open"));
  return Effect.gen(function* () {
    const service = yield* MobileDatabase;
    const error = yield* Effect.flip(service.listCache("thread"));
    expect(error).toBeInstanceOf(MobileDatabaseError);
    expect(error.operation).toBe("open");
  }).pipe(Effect.provide(layer));
});

it.effect("fails with the migrate operation when reading the schema version fails", () =>
  withDatabase(
    (service) =>
      Effect.gen(function* () {
        const error = yield* Effect.flip(service.listCache("thread"));
        expect(error).toBeInstanceOf(MobileDatabaseError);
        expect(error.operation).toBe("migrate");
      }),
    (fake) => fake.sqlite.close(),
  ),
);

it.effect("skips schema creation when user_version is already 2", () =>
  withDatabase(
    (service, fake) =>
      Effect.gen(function* () {
        expect(yield* service.listCache("thread")).toEqual([]);
        expect(fake.executed).toEqual([]);
        expect(fake.sqlite.prepare("PRAGMA user_version").get()).toEqual({ user_version: 2 });
      }),
    (fake) =>
      fake.sqlite.exec(`
        CREATE TABLE client_cache (
          environment_id TEXT NOT NULL,
          kind TEXT NOT NULL,
          cache_key TEXT NOT NULL,
          schema_version INTEGER NOT NULL,
          payload TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY (environment_id, kind, cache_key)
        ) WITHOUT ROWID;
        CREATE TABLE client_preferences (
          singleton INTEGER PRIMARY KEY NOT NULL CHECK (singleton = 1),
          payload TEXT NOT NULL,
          updated_at INTEGER NOT NULL
        );
        PRAGMA user_version = 2;
      `),
  ),
);

it.effect("creates the schema and records version 2 on a fresh database", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      expect(fake.executed[0]).toBe("PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;");
      expect(fake.executed.at(-1)).toBe("PRAGMA user_version = 2;");
      expect(fake.sqlite.prepare("PRAGMA user_version").get()).toEqual({ user_version: 2 });
      expect(fake.sqlite.prepare("PRAGMA foreign_keys").get()).toEqual({ foreign_keys: 1 });
      const objects = fake.sqlite
        .prepare("SELECT name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'")
        .all()
        .map((row) => (row as { readonly name: string }).name);
      expect(objects).toEqual(
        expect.arrayContaining([
          "client_cache",
          "client_cache_environment_updated",
          "client_preferences",
        ]),
      );
    }),
  ),
);

it.effect(
  "closes the handle and fails later operations with close when the layer closes mid-open",
  () =>
    Effect.gen(function* () {
      const fake = createFakeDatabase();
      let resolveOpen: (database: SQLiteDatabase) => void = () => undefined;
      openDatabaseAsync.mockReturnValueOnce(
        new Promise<SQLiteDatabase>((resolve) => {
          resolveOpen = resolve;
        }),
      );
      const scope = yield* Scope.make();
      const context = yield* Layer.build(layer).pipe(Effect.provideService(Scope.Scope, scope));
      const service = Context.get(context, MobileDatabase);
      const closing = yield* Scope.close(scope, Exit.void).pipe(Effect.forkChild);
      // Let the finalizer mark the layer closed before the open resolves.
      yield* Effect.yieldNow;
      resolveOpen(fake.database);
      yield* Fiber.join(closing);
      const error = yield* Effect.flip(service.listCache("thread"));
      expect(error.operation).toBe("close");
      expect(() => fake.sqlite.prepare("SELECT 1")).toThrow();
    }),
);

it.effect("loads a cached payload, or none when the row is missing", () =>
  withDatabase((service) =>
    Effect.gen(function* () {
      yield* service.saveCache(ENV_A, "thread", "key", 1, "payload");
      expect(yield* service.loadCache(ENV_A, "thread", "key")).toEqual(Option.some("payload"));
      expect(yield* service.loadCache(ENV_A, "thread", "missing")).toEqual(Option.none());
    }),
  ),
);

it.effect("expires pull-request rows after 30 days but keeps other kinds", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      const now = 40 * DAY;
      yield* TestClock.setTime(now);
      yield* service.listCache("thread");
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "pull-request",
        cacheKey: "expired",
        payload: "expired-pr",
        updatedAt: now - 31 * DAY,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "pull-request",
        cacheKey: "boundary",
        payload: "boundary-pr",
        updatedAt: now - 30 * DAY,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "old",
        payload: "old-thread",
        updatedAt: now - 31 * DAY,
      });
      expect(yield* service.loadCache(ENV_A, "pull-request", "expired")).toEqual(Option.none());
      expect(yield* service.loadCache(ENV_A, "pull-request", "boundary")).toEqual(
        Option.some("boundary-pr"),
      );
      expect(yield* service.loadCache(ENV_A, "thread", "old")).toEqual(Option.some("old-thread"));
    }),
  ),
);

it.effect("skips a pull-request payload over 4 MiB", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.saveCache(ENV_A, "pull-request", "huge", 1, "x".repeat(4 * MIB + 1));
      expect(cacheCount(fake)).toBe(0);
      yield* service.saveCache(ENV_A, "pull-request", "limit", 1, "x".repeat(4 * MIB));
      expect(cacheCount(fake)).toBe(1);
    }),
  ),
);

it.effect("upserts a cache row with its schema version and a fresh timestamp", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      const before = yield* TestClock.withLive(Clock.currentTimeMillis);
      yield* service.saveCache(ENV_A, "thread", "key", 1, "first");
      yield* service.saveCache(ENV_A, "thread", "key", 2, "second");
      const after = yield* TestClock.withLive(Clock.currentTimeMillis);
      const row = fake.sqlite
        .prepare(
          `SELECT environment_id AS environmentId, kind, cache_key AS cacheKey,
                  schema_version AS schemaVersion, payload, updated_at AS updatedAt
             FROM client_cache`,
        )
        .get() as {
        readonly environmentId: string;
        readonly kind: string;
        readonly cacheKey: string;
        readonly schemaVersion: number;
        readonly payload: string;
        readonly updatedAt: number;
      };
      expect({ ...row }).toMatchObject({
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "key",
        schemaVersion: 2,
        payload: "second",
      });
      expect(row.updatedAt).toBeGreaterThanOrEqual(before);
      expect(row.updatedAt).toBeLessThanOrEqual(after);
      expect(cacheCount(fake)).toBe(1);
    }),
  ),
);

it.effect("evicts pull-request rows beyond 256 per environment", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      const recent = (yield* TestClock.withLive(Clock.currentTimeMillis)) - DAY;
      for (let index = 0; index < 257; index++) {
        insertCacheRow(fake, {
          environmentId: "env-a",
          kind: "pull-request",
          cacheKey: `key-${index}`,
          payload: "p",
          updatedAt: recent + index,
        });
      }
      for (let index = 0; index < 3; index++) {
        insertCacheRow(fake, {
          environmentId: "env-b",
          kind: "pull-request",
          cacheKey: `other-${index}`,
          payload: "p",
          updatedAt: recent + index,
        });
      }
      yield* service.saveCache(ENV_A, "pull-request", "newest", 1, "p");
      expect(cacheCount(fake, "env-a")).toBe(256);
      expect(cacheCount(fake, "env-b")).toBe(3);
      expect(hasCacheRow(fake, "env-a", "key-0")).toBe(false);
      expect(hasCacheRow(fake, "env-a", "key-1")).toBe(false);
      expect(hasCacheRow(fake, "env-a", "key-2")).toBe(true);
      expect(hasCacheRow(fake, "env-a", "newest")).toBe(true);
    }),
  ),
);

it.effect("evicts pull-request rows beyond 32 MiB", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      const payload = "y".repeat(MIB);
      const recent = (yield* TestClock.withLive(Clock.currentTimeMillis)) - DAY;
      for (let index = 0; index < 33; index++) {
        insertCacheRow(fake, {
          environmentId: "env-a",
          kind: "pull-request",
          cacheKey: `key-${index}`,
          payload,
          updatedAt: recent + index,
        });
      }
      yield* service.saveCache(ENV_A, "pull-request", "newest", 1, "p");
      const total = fake.sqlite
        .prepare(
          "SELECT COALESCE(SUM(LENGTH(CAST(payload AS BLOB))), 0) AS bytes FROM client_cache",
        )
        .get() as { readonly bytes: number };
      expect(total.bytes).toBeLessThanOrEqual(32 * MIB);
      expect(hasCacheRow(fake, "env-a", "key-0")).toBe(false);
      expect(hasCacheRow(fake, "env-a", "newest")).toBe(true);
    }),
  ),
);

it.effect("evicts pull-request rows older than 30 days", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "pull-request",
        cacheKey: "stale",
        payload: "p",
        updatedAt: (yield* TestClock.withLive(Clock.currentTimeMillis)) - 31 * DAY,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "pull-request",
        cacheKey: "recent",
        payload: "p",
        updatedAt: (yield* TestClock.withLive(Clock.currentTimeMillis)) - DAY,
      });
      yield* service.saveCache(ENV_A, "pull-request", "newest", 1, "p");
      expect(hasCacheRow(fake, "env-a", "stale")).toBe(false);
      expect(hasCacheRow(fake, "env-a", "recent")).toBe(true);
    }),
  ),
);

it.effect("never evicts other kinds", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      for (let index = 0; index < 300; index++) {
        insertCacheRow(fake, {
          environmentId: "env-a",
          kind: "thread",
          cacheKey: `key-${index}`,
          payload: "p",
          updatedAt: 1_000 + index,
        });
      }
      yield* service.saveCache(ENV_A, "thread", "newest", 1, "p");
      expect(cacheCount(fake)).toBe(301);
    }),
  ),
);

it.effect("lists cached payloads ordered by update time", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "third",
        payload: "third",
        updatedAt: 3,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "first",
        payload: "first",
        updatedAt: 1,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "second",
        payload: "second",
        updatedAt: 2,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "pull-request",
        cacheKey: "ignored",
        payload: "ignored",
        updatedAt: 0,
      });
      expect(yield* service.listCache("thread")).toEqual(["first", "second", "third"]);
    }),
  ),
);

it.effect("removes exactly the requested cache row", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "k1",
        payload: "a",
        updatedAt: 1,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "k2",
        payload: "b",
        updatedAt: 2,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "pull-request",
        cacheKey: "k1",
        payload: "c",
        updatedAt: 3,
      });
      insertCacheRow(fake, {
        environmentId: "env-b",
        kind: "thread",
        cacheKey: "k1",
        payload: "d",
        updatedAt: 4,
      });
      yield* service.removeCache(ENV_A, "thread", "k1");
      expect(cacheCount(fake)).toBe(3);
      expect(
        fake.sqlite
          .prepare(
            "SELECT environment_id AS e, kind, cache_key AS k FROM client_cache ORDER BY updated_at",
          )
          .all(),
      ).toEqual([
        { e: "env-a", kind: "thread", k: "k2" },
        { e: "env-a", kind: "pull-request", k: "k1" },
        { e: "env-b", kind: "thread", k: "k1" },
      ]);
    }),
  ),
);

it.effect("clears one kind in one environment", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "k1",
        payload: "a",
        updatedAt: 1,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "k2",
        payload: "b",
        updatedAt: 2,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "pull-request",
        cacheKey: "k1",
        payload: "c",
        updatedAt: 3,
      });
      insertCacheRow(fake, {
        environmentId: "env-b",
        kind: "thread",
        cacheKey: "k1",
        payload: "d",
        updatedAt: 4,
      });
      yield* service.clearCacheKind(ENV_A, "thread");
      expect(cacheCount(fake, "env-a")).toBe(1);
      expect(cacheCount(fake, "env-b")).toBe(1);
      expect(hasCacheRow(fake, "env-a", "k1")).toBe(true);
      expect(hasCacheRow(fake, "env-a", "k2")).toBe(false);
    }),
  ),
);

it.effect("clears one environment across kinds", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "k1",
        payload: "a",
        updatedAt: 1,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "pull-request",
        cacheKey: "k1",
        payload: "b",
        updatedAt: 2,
      });
      insertCacheRow(fake, {
        environmentId: "env-b",
        kind: "thread",
        cacheKey: "k1",
        payload: "c",
        updatedAt: 3,
      });
      yield* service.clearEnvironmentCache(ENV_A);
      expect(cacheCount(fake, "env-a")).toBe(0);
      expect(cacheCount(fake, "env-b")).toBe(1);
    }),
  ),
);

it.effect("clears every cache", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "thread",
        cacheKey: "k1",
        payload: "a",
        updatedAt: 1,
      });
      insertCacheRow(fake, {
        environmentId: "env-b",
        kind: "pull-request",
        cacheKey: "k1",
        payload: "b",
        updatedAt: 2,
      });
      yield* service.clearAllCaches;
      expect(cacheCount(fake)).toBe(0);
    }),
  ),
);

it.effect("summarizes cache rows with their byte size", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      insertCacheRow(fake, {
        environmentId: "env-b",
        kind: "thread",
        cacheKey: "k1",
        payload: "héllo",
        updatedAt: 1,
      });
      insertCacheRow(fake, {
        environmentId: "env-b",
        kind: "thread",
        cacheKey: "k2",
        payload: "héllo",
        updatedAt: 2,
      });
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "pull-request",
        cacheKey: "k1",
        payload: "x",
        updatedAt: 3,
      });
      expect(yield* service.inspectCaches).toEqual([
        { environmentId: "env-a", kind: "pull-request", recordCount: 1, payloadBytes: 1 },
        { environmentId: "env-b", kind: "thread", recordCount: 2, payloadBytes: 12 },
      ]);
    }),
  ),
);

it.effect("fails inspect-caches on a malformed summary row", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      insertCacheRow(fake, {
        environmentId: "env-a",
        kind: "bogus",
        cacheKey: "k1",
        payload: "x",
        updatedAt: 1,
      });
      const error = yield* Effect.flip(service.inspectCaches);
      expect(error).toBeInstanceOf(MobileDatabaseError);
      expect(error.operation).toBe("inspect-caches");
    }),
  ),
);

it.effect("loads no preferences, then the saved singleton", () =>
  withDatabase((service) =>
    Effect.gen(function* () {
      expect(yield* service.loadPreferencesJson).toEqual(Option.none());
      yield* service.savePreferencesJson('{"themeMode":"dark"}', 42);
      expect(yield* service.loadPreferencesJson).toEqual(
        Option.some({ payload: '{"themeMode":"dark"}', updatedAt: 42 }),
      );
    }),
  ),
);

it.effect("upserts the singleton preferences row", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.savePreferencesJson("first", 1);
      yield* service.savePreferencesJson("second", 2);
      const rows = fake.sqlite
        .prepare("SELECT singleton, payload, updated_at AS updatedAt FROM client_preferences")
        .all();
      expect(rows.map((row) => ({ ...row }))).toEqual([
        { singleton: 1, payload: "second", updatedAt: 2 },
      ]);
    }),
  ),
);

it.effect("keeps each failing operation's own tag", () =>
  withDatabase((service, fake) =>
    Effect.gen(function* () {
      yield* service.listCache("thread");
      fake.sqlite.close();
      const operations = [
        ["load-cache", service.loadCache(ENV_A, "thread", "key")],
        ["list-cache", service.listCache("thread")],
        ["save-cache", service.saveCache(ENV_A, "thread", "key", 1, "payload")],
        ["remove-cache", service.removeCache(ENV_A, "thread", "key")],
        ["clear-cache-kind", service.clearCacheKind(ENV_A, "thread")],
        ["clear-environment-cache", service.clearEnvironmentCache(ENV_A)],
        ["clear-all-caches", service.clearAllCaches],
        ["inspect-caches", service.inspectCaches],
        ["load-preferences", service.loadPreferencesJson],
        ["save-preferences", service.savePreferencesJson("{}", 1)],
      ] as const;
      for (const [operation, effect] of operations) {
        const error = yield* Effect.flip(effect);
        expect(error).toBeInstanceOf(MobileDatabaseError);
        expect(error.operation).toBe(operation);
      }
    }),
  ),
);
