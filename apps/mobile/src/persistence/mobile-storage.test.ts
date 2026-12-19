import { expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Layer from "effect/Layer";
import { beforeEach, vi } from "vite-plus/test";

import { MobileSecureStorage, MobileSecureStorageError } from "./mobile-secure-storage";
import { layer as mobileStorageLayer, MobileStorage } from "./mobile-storage";

vi.mock("expo-secure-store", () => ({}));

const uuid = vi.hoisted(() => ({ uuidv4: vi.fn(() => "generated-device-id") }));
vi.mock("../lib/uuid", () => uuid);

// The keys are private to mobile-storage.ts; seeding and reading the mock map
// by their literal names also pins what is written to secure storage.
const DEVICE_ID_KEY = "t3code.agent-awareness.device-id";
const REGISTRATION_KEY = "t3code.agent-awareness.registration";
const SHORTCUTS_KEY = "appshare.recent-thread-shortcuts";

beforeEach(() => {
  uuid.uuidv4.mockClear();
});

function makeSecureStorage(initial: Readonly<Record<string, string>> = {}) {
  const values = new Map(Object.entries(initial));
  const writes: Array<{ key: string; value: string }> = [];
  const layer = Layer.mock(MobileSecureStorage, {
    getItem: (key) => Effect.sync(() => values.get(key) ?? null),
    setItem: (key, value) =>
      Effect.sync(() => {
        writes.push({ key, value });
        values.set(key, value);
      }),
    removeItem: (key) =>
      Effect.sync(() => {
        values.delete(key);
      }),
  });
  return {
    layer,
    values,
    writes,
    run: <A, E>(effect: Effect.Effect<A, E, MobileStorage>) =>
      Effect.provide(effect, mobileStorageLayer.pipe(Layer.provide(layer))),
  };
}

it.effect("reuses a stored device id without writing", () => {
  const secure = makeSecureStorage({ [DEVICE_ID_KEY]: "stored-device-id" });
  return secure.run(
    Effect.gen(function* () {
      const storage = yield* MobileStorage;
      expect(yield* storage.loadOrCreateAgentAwarenessDeviceId).toBe("stored-device-id");
      expect(uuid.uuidv4).not.toHaveBeenCalled();
      expect(secure.writes).toEqual([]);
    }),
  );
});

it.effect("creates and stores a device id when the stored one is missing or blank", () => {
  return Effect.gen(function* () {
    const cases: ReadonlyArray<Record<string, string>> = [{}, { [DEVICE_ID_KEY]: "   " }];
    for (const initial of cases) {
      const secure = makeSecureStorage(initial);
      const id = yield* secure.run(
        Effect.gen(function* () {
          const storage = yield* MobileStorage;
          return yield* storage.loadOrCreateAgentAwarenessDeviceId;
        }),
      );
      expect(id).toBe("generated-device-id");
      expect(secure.values.get(DEVICE_ID_KEY)).toBe("generated-device-id");
      expect(secure.writes).toEqual([{ key: DEVICE_ID_KEY, value: "generated-device-id" }]);
    }
  });
});

it.effect("creates one device id for concurrent reads", () => {
  const secure = makeSecureStorage();
  return secure.run(
    Effect.gen(function* () {
      const storage = yield* MobileStorage;
      const ids = yield* Effect.all(
        [storage.loadOrCreateAgentAwarenessDeviceId, storage.loadOrCreateAgentAwarenessDeviceId],
        { concurrency: "unbounded" },
      );
      expect(ids).toEqual(["generated-device-id", "generated-device-id"]);
      expect(uuid.uuidv4).toHaveBeenCalledTimes(1);
      expect(secure.writes).toEqual([{ key: DEVICE_ID_KEY, value: "generated-device-id" }]);
    }),
  );
});

it.effect("loads the stored device id and returns null for a missing or blank one", () => {
  return Effect.gen(function* () {
    const load = (initial: Record<string, string>) => {
      const secure = makeSecureStorage(initial);
      return secure.run(
        Effect.gen(function* () {
          const storage = yield* MobileStorage;
          return yield* storage.loadAgentAwarenessDeviceId;
        }),
      );
    };
    expect(yield* load({ [DEVICE_ID_KEY]: "stored-device-id" })).toBe("stored-device-id");
    expect(yield* load({})).toBeNull();
    expect(yield* load({ [DEVICE_ID_KEY]: "  " })).toBeNull();
  });
});

it.effect("returns null for an empty, invalid or incomplete registration record", () => {
  const secure = makeSecureStorage();
  const values = [
    "",
    "{not-json",
    "42",
    JSON.stringify({ signature: "signature" }),
    JSON.stringify({ identity: "identity" }),
    JSON.stringify({ identity: 42, signature: "signature" }),
    JSON.stringify({ identity: "identity", signature: 7 }),
  ];
  return secure.run(
    Effect.gen(function* () {
      const storage = yield* MobileStorage;
      for (const value of values) {
        secure.values.set(REGISTRATION_KEY, value);
        expect(yield* storage.loadAgentAwarenessRegistrationRecord).toBeNull();
      }
    }),
  );
});

it.effect("keeps pushToStartToken only when it is a non-empty string", () => {
  const secure = makeSecureStorage();
  const cases = [
    { token: "", expected: undefined },
    { token: 42, expected: undefined },
    { token: "push-token", expected: "push-token" },
  ];
  return secure.run(
    Effect.gen(function* () {
      const storage = yield* MobileStorage;
      for (const { token, expected } of cases) {
        secure.values.set(
          REGISTRATION_KEY,
          JSON.stringify({ identity: "identity", signature: "signature", pushToStartToken: token }),
        );
        expect(yield* storage.loadAgentAwarenessRegistrationRecord).toEqual({
          identity: "identity",
          signature: "signature",
          ...(expected ? { pushToStartToken: expected } : {}),
        });
      }
    }),
  );
});

it.effect("returns no shortcuts for a missing, invalid or threadless payload", () => {
  const secure = makeSecureStorage();
  const payloads = [undefined, "{not-json", JSON.stringify({})];
  return secure.run(
    Effect.gen(function* () {
      const storage = yield* MobileStorage;
      for (const payload of payloads) {
        if (payload === undefined) secure.values.delete(SHORTCUTS_KEY);
        else secure.values.set(SHORTCUTS_KEY, payload);
        expect(yield* storage.loadRecentThreadShortcuts).toEqual([]);
      }
    }),
  );
});

it.effect("keeps only shortcuts with non-empty ids and a string title", () => {
  const kept = { environmentId: "environment-a", threadId: "thread-a", title: "Alpha" };
  const alsoKept = { environmentId: "environment-b", threadId: "thread-b", title: "Beta" };
  const secure = makeSecureStorage({
    [SHORTCUTS_KEY]: JSON.stringify({
      threads: [
        kept,
        { environmentId: "", threadId: "thread", title: "empty environment" },
        { environmentId: 1, threadId: "thread", title: "non-string environment" },
        { environmentId: "environment", threadId: "", title: "empty thread" },
        { environmentId: "environment", threadId: 2, title: "non-string thread" },
        { environmentId: "environment", threadId: "thread", title: 3 },
        null,
        alsoKept,
      ],
    }),
  });
  return secure.run(
    Effect.gen(function* () {
      const storage = yield* MobileStorage;
      expect(yield* storage.loadRecentThreadShortcuts).toEqual([kept, alsoKept]);
    }),
  );
});

it.effect("saves the registration record and clears it", () => {
  const secure = makeSecureStorage();
  const record = { identity: "identity", signature: "signature", pushToStartToken: "push-token" };
  return secure.run(
    Effect.gen(function* () {
      const storage = yield* MobileStorage;
      yield* storage.saveAgentAwarenessRegistrationRecord(record);
      expect(JSON.parse(secure.values.get(REGISTRATION_KEY) ?? "")).toEqual(record);
      yield* storage.clearAgentAwarenessRegistrationRecord;
      expect(secure.values.get(REGISTRATION_KEY)).toBe("");
    }),
  );
});

it.effect("saves recent thread shortcuts under a threads payload", () => {
  const secure = makeSecureStorage();
  const threads = [{ environmentId: "environment", threadId: "thread", title: "Title" }];
  return secure.run(
    Effect.gen(function* () {
      const storage = yield* MobileStorage;
      yield* storage.saveRecentThreadShortcuts(threads);
      expect(JSON.parse(secure.values.get(SHORTCUTS_KEY) ?? "")).toEqual({ threads });
    }),
  );
});

it.effect("fails with MobileStorageEncodeError when a value cannot be encoded as JSON", () => {
  const secure = makeSecureStorage();
  return secure.run(
    Effect.gen(function* () {
      const storage = yield* MobileStorage;
      const error = yield* Effect.flip(
        storage.saveAgentAwarenessRegistrationRecord({
          identity: "identity",
          signature: 1n as never,
        }),
      );
      expect(error._tag).toBe("MobileStorageEncodeError");
      expect(secure.writes).toEqual([]);
    }),
  );
});

it.effect("passes a secure-store failure through", () => {
  const failure = new MobileSecureStorageError({
    operation: "read",
    key: REGISTRATION_KEY,
    cause: "offline",
  });
  const layer = Layer.mock(MobileSecureStorage, {
    getItem: (key) => (key === REGISTRATION_KEY ? Effect.fail(failure) : Effect.succeed(null)),
  });
  return Effect.gen(function* () {
    const storage = yield* MobileStorage;
    expect(yield* Effect.flip(storage.loadAgentAwarenessRegistrationRecord)).toBe(failure);
  }).pipe(Effect.provide(mobileStorageLayer.pipe(Layer.provide(layer))));
});
