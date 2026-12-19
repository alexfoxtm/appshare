import { ConnectionTransientError } from "@t3tools/client-runtime/connection";
import {
  ConnectionCatalogDocument,
  EMPTY_CONNECTION_CATALOG_DOCUMENT,
} from "@t3tools/client-runtime/platform";
import { EnvironmentId } from "@t3tools/contracts";
import { describe, expect, it } from "@effect/vitest";
import * as Deferred from "effect/Deferred";
import * as Effect from "effect/Effect";
import * as Fiber from "effect/Fiber";
import * as Logger from "effect/Logger";
import * as Schema from "effect/Schema";
import { vi } from "vite-plus/test";

vi.mock("expo-secure-store", () => ({
  deleteItemAsync: vi.fn(),
  getItemAsync: vi.fn(),
  setItemAsync: vi.fn(),
}));

vi.mock("./migration", () => ({
  migrateLegacyConnectionCatalog: vi.fn(),
}));

import * as MobileSecureStorage from "../persistence/mobile-secure-storage";
import { CONNECTION_CATALOG_KEY, LEGACY_CONNECTIONS_KEY, make } from "./catalog-store";
import { migrateLegacyConnectionCatalog } from "./migration";

const encodeCatalog = Schema.encodeSync(Schema.fromJsonString(ConnectionCatalogDocument));
const decodeCatalog = Schema.decodeSync(Schema.fromJsonString(ConnectionCatalogDocument));
const migrate = vi.mocked(migrateLegacyConnectionCatalog);

const DOCUMENT = {
  ...EMPTY_CONNECTION_CATALOG_DOCUMENT,
  disabledEnvironmentIds: [EnvironmentId.make("disabled-environment")],
  pinnedEnvironmentIds: [EnvironmentId.make("pinned-environment")],
} as const;

const LEGACY_DOCUMENT = {
  ...EMPTY_CONNECTION_CATALOG_DOCUMENT,
  pinnedEnvironmentIds: [EnvironmentId.make("legacy-environment")],
};

type StorageOperation = "getItem" | "removeItem" | "setItem";

interface StorageOptions {
  readonly fail?: {
    readonly operation: StorageOperation;
    readonly key: string;
  };
  readonly beforeGetItem?: (key: string) => Effect.Effect<void> | undefined;
}

function makeStorage(initial: Readonly<Record<string, string>>, options: StorageOptions = {}) {
  const values = new Map(Object.entries(initial));
  const calls = {
    getItem: [] as Array<string>,
    setItem: [] as Array<readonly [string, string]>,
    removeItem: [] as Array<string>,
  };
  const storageError = (operation: StorageOperation, key: string) =>
    new MobileSecureStorage.MobileSecureStorageError({
      operation: operation === "getItem" ? "read" : operation === "setItem" ? "write" : "delete",
      key,
      cause: new Error(`${operation} failed`),
    });
  const storage = MobileSecureStorage.MobileSecureStorage.of({
    getItem: (key) =>
      Effect.gen(function* () {
        calls.getItem.push(key);
        const before = options.beforeGetItem?.(key);
        if (before !== undefined) {
          yield* before;
        }
        if (options.fail?.operation === "getItem" && options.fail.key === key) {
          return yield* Effect.fail(storageError("getItem", key));
        }
        return values.get(key) ?? null;
      }),
    setItem: (key, value) =>
      Effect.gen(function* () {
        calls.setItem.push([key, value] as const);
        if (options.fail?.operation === "setItem" && options.fail.key === key) {
          return yield* Effect.fail(storageError("setItem", key));
        }
        values.set(key, value);
      }),
    removeItem: (key) =>
      Effect.gen(function* () {
        calls.removeItem.push(key);
        if (options.fail?.operation === "removeItem" && options.fail.key === key) {
          return yield* Effect.fail(storageError("removeItem", key));
        }
        values.delete(key);
      }),
  });
  return { calls, storage, values };
}

const makeStore = (memory: ReturnType<typeof makeStorage>) =>
  make().pipe(Effect.provideService(MobileSecureStorage.MobileSecureStorage, memory.storage));

function collectLogs() {
  const lines: Array<string> = [];
  const logger = Logger.make(({ message }) => {
    lines.push(message.map(String).join(" "));
  });
  return { layer: Logger.layer([logger]), lines };
}

describe("mobile connection catalog store", () => {
  it.effect("serves a second read from the cache without another storage read", () =>
    Effect.gen(function* () {
      const memory = makeStorage({ [CONNECTION_CATALOG_KEY]: encodeCatalog(DOCUMENT) });
      const store = yield* makeStore(memory);

      expect(yield* store.read).toEqual(DOCUMENT);
      expect(yield* store.read).toEqual(DOCUMENT);
      expect(memory.calls.getItem).toEqual([CONNECTION_CATALOG_KEY]);
    }),
  );

  it.effect("decodes a valid stored document to the same document", () =>
    Effect.gen(function* () {
      const memory = makeStorage({ [CONNECTION_CATALOG_KEY]: encodeCatalog(DOCUMENT) });
      const store = yield* makeStore(memory);

      expect(yield* store.read).toEqual(DOCUMENT);
    }),
  );

  it.effect("removes and logs a corrupt catalog before falling back to the legacy key", () => {
    const logs = collectLogs();
    return Effect.gen(function* () {
      const memory = makeStorage({
        [CONNECTION_CATALOG_KEY]: "{not-json",
        [LEGACY_CONNECTIONS_KEY]: "legacy-connections",
      });
      migrate.mockReturnValue(Effect.succeed(LEGACY_DOCUMENT));
      const store = yield* makeStore(memory);

      expect(yield* store.read).toEqual(LEGACY_DOCUMENT);
      expect(memory.calls.removeItem).toEqual([CONNECTION_CATALOG_KEY, LEGACY_CONNECTIONS_KEY]);
      expect(
        logs.lines.some((line) => line.includes("Discarding corrupt mobile connection catalog")),
      ).toBe(true);
    }).pipe(Effect.provide(logs.layer));
  });

  it.effect("returns the empty document for an empty or whitespace legacy value without writing", () =>
    Effect.gen(function* () {
      for (const legacy of ["", "   "]) {
        const memory = makeStorage({ [LEGACY_CONNECTIONS_KEY]: legacy });
        const store = yield* makeStore(memory);

        expect(yield* store.read).toEqual(EMPTY_CONNECTION_CATALOG_DOCUMENT);
        expect(memory.calls.setItem).toEqual([]);
        expect(memory.calls.removeItem).toEqual([]);
        migrate.mockReset();
      }
      expect(migrate).not.toHaveBeenCalled();
    }),
  );

  it.effect("migrates a legacy value, writes the encoded catalog and removes the legacy key", () =>
    Effect.gen(function* () {
      const memory = makeStorage({ [LEGACY_CONNECTIONS_KEY]: "legacy-connections" });
      migrate.mockReturnValue(Effect.succeed(LEGACY_DOCUMENT));
      const store = yield* makeStore(memory);

      expect(yield* store.read).toEqual(LEGACY_DOCUMENT);
      expect(memory.calls.setItem).toEqual([
        [CONNECTION_CATALOG_KEY, encodeCatalog(LEGACY_DOCUMENT)],
      ]);
      expect(memory.calls.removeItem).toEqual([LEGACY_CONNECTIONS_KEY]);
      expect(decodeCatalog(memory.values.get(CONNECTION_CATALOG_KEY)!)).toEqual(LEGACY_DOCUMENT);
    }),
  );

  it.effect("discards a failed legacy migration to empty after removing the corrupt catalog", () => {
    const logs = collectLogs();
    return Effect.gen(function* () {
      const memory = makeStorage({
        [CONNECTION_CATALOG_KEY]: "{not-json",
        [LEGACY_CONNECTIONS_KEY]: "legacy-connections",
      });
      migrate.mockReturnValue(Effect.fail(new Error("broken legacy")) as never);
      const store = yield* makeStore(memory);

      expect(yield* store.read).toEqual(EMPTY_CONNECTION_CATALOG_DOCUMENT);
      expect(memory.calls.removeItem).toEqual([CONNECTION_CATALOG_KEY, LEGACY_CONNECTIONS_KEY]);
      expect(memory.calls.setItem).toEqual([
        [CONNECTION_CATALOG_KEY, encodeCatalog(EMPTY_CONNECTION_CATALOG_DOCUMENT)],
      ]);
      expect(
        logs.lines.some((line) => line.includes("Discarding corrupt legacy mobile connections")),
      ).toBe(true);
    }).pipe(Effect.provide(logs.layer));
  });

  describe("error mapping", () => {
    it.effect("maps a getItem failure to a load error", () =>
      Effect.gen(function* () {
        const memory = makeStorage(
          {},
          { fail: { operation: "getItem", key: CONNECTION_CATALOG_KEY } },
        );
        const store = yield* makeStore(memory);

        const error = yield* Effect.flip(store.read);
        expect(error).toBeInstanceOf(ConnectionTransientError);
        expect(error.reason).toBe("remote-unavailable");
        expect(error.detail).toContain("Could not load the local connection catalog");
      }),
    );

    it.effect("maps a setItem failure to a save error", () =>
      Effect.gen(function* () {
        const memory = makeStorage(
          { [CONNECTION_CATALOG_KEY]: encodeCatalog(DOCUMENT) },
          { fail: { operation: "setItem", key: CONNECTION_CATALOG_KEY } },
        );
        const store = yield* makeStore(memory);

        const error = yield* Effect.flip(store.update((document) => document));
        expect(error).toBeInstanceOf(ConnectionTransientError);
        expect(error.detail).toContain("Could not save the local connection catalog");
      }),
    );

    it.effect("maps a removeItem failure to a delete error", () =>
      Effect.gen(function* () {
        const memory = makeStorage(
          { [CONNECTION_CATALOG_KEY]: "{not-json" },
          { fail: { operation: "removeItem", key: CONNECTION_CATALOG_KEY } },
        );
        const store = yield* makeStore(memory);

        const error = yield* Effect.flip(store.read);
        expect(error).toBeInstanceOf(ConnectionTransientError);
        expect(error.detail).toContain("Could not delete the local connection catalog");
      }),
    );

    it.effect("maps an encode failure to an encode error", () =>
      Effect.gen(function* () {
        const memory = makeStorage({ [CONNECTION_CATALOG_KEY]: encodeCatalog(DOCUMENT) });
        const store = yield* makeStore(memory);

        const error = yield* Effect.flip(
          store.update(
            (document) =>
              ({ ...document, schemaVersion: 2 }) as unknown as typeof DOCUMENT,
          ),
        );
        expect(error).toBeInstanceOf(ConnectionTransientError);
        expect(error.detail).toContain("Could not encode the local connection catalog");
        expect(memory.calls.setItem).toEqual([]);
      }),
    );
  });

  it.effect("updates the stored value and the cache so the next read skips storage", () =>
    Effect.gen(function* () {
      const memory = makeStorage({ [CONNECTION_CATALOG_KEY]: encodeCatalog(DOCUMENT) });
      const store = yield* makeStore(memory);
      expect(yield* store.read).toEqual(DOCUMENT);

      const next = {
        ...DOCUMENT,
        pinnedEnvironmentIds: [EnvironmentId.make("newly-pinned-environment")],
      };
      yield* store.update(() => next);

      expect(memory.calls.setItem).toEqual([[CONNECTION_CATALOG_KEY, encodeCatalog(next)]]);
      expect(yield* store.read).toEqual(next);
      expect(memory.calls.getItem).toEqual([CONNECTION_CATALOG_KEY]);
    }),
  );

  it.effect("serializes an update behind a pending read so it sees that read's result", () =>
    Effect.gen(function* () {
      const gate = yield* Deferred.make<void>();
      const started = yield* Deferred.make<void>();
      const memory = makeStorage(
        { [CONNECTION_CATALOG_KEY]: encodeCatalog(DOCUMENT) },
        {
          beforeGetItem: (key) =>
            key === CONNECTION_CATALOG_KEY
              ? Effect.gen(function* () {
                  yield* Deferred.succeed(started, undefined);
                  yield* Deferred.await(gate);
                })
              : undefined,
        },
      );
      const store = yield* makeStore(memory);

      const pendingRead = yield* store.read.pipe(Effect.forkChild({ startImmediately: true }));
      yield* Deferred.await(started);

      const seen: Array<unknown> = [];
      const queuedUpdate = yield* store
        .update((document) => {
          seen.push(document);
          return document;
        })
        .pipe(Effect.forkChild({ startImmediately: true }));

      yield* Effect.yieldNow;
      expect(seen).toEqual([]);

      yield* Deferred.succeed(gate, undefined);
      const readResult = yield* Fiber.join(pendingRead);
      yield* Fiber.join(queuedUpdate);

      expect(seen).toEqual([readResult]);
      expect(memory.calls.getItem).toEqual([CONNECTION_CATALOG_KEY]);
    }),
  );
});
