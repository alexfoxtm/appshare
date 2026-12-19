/**
 * Pins the managed relay access-token cache in secure storage: a valid v1 cache
 * round-trips, and every read/decode/encode/write/clear failure is logged with
 * its operation and key while `load` falls back to empty and `save`/`clear` stay
 * ignored instead of surfacing.
 */

import { describe, expect, it } from "@effect/vitest";
import type { ManagedRelay } from "@t3tools/client-runtime/relay";
import * as Effect from "effect/Effect";
import * as Logger from "effect/Logger";
import { beforeEach, vi } from "vite-plus/test";

const harness = vi.hoisted(() => ({
  secureStore: {
    getItemAsync: vi.fn(),
    setItemAsync: vi.fn(),
    deleteItemAsync: vi.fn(),
  },
}));

vi.mock("expo-secure-store", () => harness.secureStore);

import {
  ManagedRelayTokenStoreError,
  managedRelayAccessTokenStore,
} from "./managedRelayTokenStore";

const STORAGE_KEY = "t3code.cloud.relay-access-tokens";

const ENTRY: ManagedRelay.ManagedRelayAccessTokenCacheEntry = {
  accountId: "account-1",
  clientId: "t3-mobile",
  relayUrl: "https://relay.example",
  thumbprint: "thumbprint-1",
  scopes: ["environment:connect", "mobile:registration"],
  accessToken: "access-token-1",
  expiresAtMillis: 1_800_000_000_000,
};

const SECOND_ENTRY: ManagedRelay.ManagedRelayAccessTokenCacheEntry = {
  ...ENTRY,
  accountId: "account-2",
  clientId: "t3-web",
  scopes: ["environment:status"],
  accessToken: "access-token-2",
};

type StoreLog = {
  readonly operation: string;
  readonly storageKey: string;
  readonly cause: unknown;
};

function collectLogs() {
  const lines: Array<ReadonlyArray<unknown>> = [];
  const logger: Logger.Logger<unknown, void> = Logger.make(({ message }) => {
    lines.push(Array.isArray(message) ? (message as ReadonlyArray<unknown>) : [message]);
  });
  return { layer: Logger.layer([logger]), lines };
}

function storeLogs(lines: ReadonlyArray<ReadonlyArray<unknown>>): ReadonlyArray<StoreLog> {
  return lines.flatMap((line) =>
    line.filter(
      (part): part is StoreLog =>
        typeof part === "object" &&
        part !== null &&
        "operation" in part &&
        "storageKey" in part &&
        "cause" in part,
    ),
  );
}

function expectStoreError(
  lines: ReadonlyArray<ReadonlyArray<unknown>>,
  operation: ManagedRelayTokenStoreError["operation"],
) {
  const logs = storeLogs(lines);
  expect(logs).toHaveLength(1);
  const [log] = logs;
  expect(log!.storageKey).toBe(STORAGE_KEY);

  const error = log!.cause;
  expect(error).toBeInstanceOf(ManagedRelayTokenStoreError);
  const storeError = error as ManagedRelayTokenStoreError;
  expect(storeError._tag).toBe("ManagedRelayTokenStoreError");
  expect(storeError.operation).toBe(operation);
  expect(storeError.storageKey).toBe(STORAGE_KEY);
  expect(storeError.message).toBe(
    `Managed relay token store operation "${operation}" failed for key "${STORAGE_KEY}".`,
  );
}

beforeEach(() => {
  harness.secureStore.getItemAsync.mockReset();
  harness.secureStore.setItemAsync.mockReset();
  harness.secureStore.deleteItemAsync.mockReset();
  harness.secureStore.setItemAsync.mockResolvedValue(undefined);
  harness.secureStore.deleteItemAsync.mockResolvedValue(undefined);
});

describe("managed relay access-token store", () => {
  it.effect("load returns no entries when nothing is stored", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(null);

      expect(yield* managedRelayAccessTokenStore.load).toEqual([]);
      expect(harness.secureStore.getItemAsync).toHaveBeenCalledWith(STORAGE_KEY);
      expect(harness.secureStore.setItemAsync).not.toHaveBeenCalled();
      expect(harness.secureStore.deleteItemAsync).not.toHaveBeenCalled();
    }),
  );

  it.effect("load decodes a version-1 JSON cache into its entries", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(
        JSON.stringify({ version: 1, entries: [ENTRY, SECOND_ENTRY] }),
      );

      expect(yield* managedRelayAccessTokenStore.load).toEqual([ENTRY, SECOND_ENTRY]);
    }),
  );

  it.effect("load maps malformed JSON, a wrong version and a bad entry to decode", () => {
    const logs = collectLogs();
    return Effect.gen(function* () {
      const invalidCaches = [
        "{not-json",
        JSON.stringify({ version: 2, entries: [ENTRY] }),
        JSON.stringify({ version: 1, entries: [{ ...ENTRY, clientId: "t3-desktop" }] }),
      ];

      for (const cache of invalidCaches) {
        logs.lines.length = 0;
        harness.secureStore.getItemAsync.mockResolvedValue(cache);

        expect(yield* managedRelayAccessTokenStore.load).toEqual([]);
        expectStoreError(logs.lines, "decode");
      }
    }).pipe(Effect.provide(logs.layer));
  });

  it.effect("load maps a read rejection to read", () => {
    const logs = collectLogs();
    return Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockRejectedValue(new Error("secure store unavailable"));

      expect(yield* managedRelayAccessTokenStore.load).toEqual([]);
      expectStoreError(logs.lines, "read");
    }).pipe(Effect.provide(logs.layer));
  });

  it.effect("save encodes { version: 1, entries } under the cache key", () =>
    Effect.gen(function* () {
      yield* managedRelayAccessTokenStore.save([ENTRY, SECOND_ENTRY]);

      expect(harness.secureStore.setItemAsync).toHaveBeenCalledTimes(1);
      const [key, encoded] = harness.secureStore.setItemAsync.mock.calls[0]!;
      expect(key).toBe(STORAGE_KEY);
      expect(JSON.parse(encoded)).toEqual({ version: 1, entries: [ENTRY, SECOND_ENTRY] });
    }),
  );

  it.effect("save logs an encode failure and does not write", () => {
    const logs = collectLogs();
    return Effect.gen(function* () {
      yield* managedRelayAccessTokenStore.save([
        {
          ...ENTRY,
          scopes: ["not-a-scope"],
        } as unknown as ManagedRelay.ManagedRelayAccessTokenCacheEntry,
      ]);

      expect(harness.secureStore.setItemAsync).not.toHaveBeenCalled();
      expectStoreError(logs.lines, "encode");
    }).pipe(Effect.provide(logs.layer));
  });

  it.effect("save logs a write failure", () => {
    const logs = collectLogs();
    return Effect.gen(function* () {
      harness.secureStore.setItemAsync.mockRejectedValue(new Error("disk full"));

      yield* managedRelayAccessTokenStore.save([ENTRY]);

      expect(harness.secureStore.setItemAsync).toHaveBeenCalledWith(
        STORAGE_KEY,
        expect.any(String),
      );
      expectStoreError(logs.lines, "write");
    }).pipe(Effect.provide(logs.layer));
  });

  it.effect("clear deletes the cache key", () =>
    Effect.gen(function* () {
      yield* managedRelayAccessTokenStore.clear;

      expect(harness.secureStore.deleteItemAsync).toHaveBeenCalledWith(STORAGE_KEY);
    }),
  );

  it.effect("clear logs a delete failure", () => {
    const logs = collectLogs();
    return Effect.gen(function* () {
      harness.secureStore.deleteItemAsync.mockRejectedValue(new Error("delete failed"));

      yield* managedRelayAccessTokenStore.clear;

      expectStoreError(logs.lines, "clear");
    }).pipe(Effect.provide(logs.layer));
  });
});
