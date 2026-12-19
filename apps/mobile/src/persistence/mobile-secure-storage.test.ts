import { expect, it } from "@effect/vitest";
import * as Effect from "effect/Effect";
import * as Exit from "effect/Exit";
import { beforeEach, vi } from "vite-plus/test";

import { layer, MobileSecureStorage, MobileSecureStorageError } from "./mobile-secure-storage";

const secureStore = vi.hoisted(() => ({
  getItemAsync: vi.fn(),
  setItemAsync: vi.fn(),
  deleteItemAsync: vi.fn(),
}));

vi.mock("expo-secure-store", () => secureStore);

const failure = new Error("keychain unavailable");

beforeEach(() => {
  vi.resetAllMocks();
  secureStore.getItemAsync.mockResolvedValue(null);
  secureStore.setItemAsync.mockResolvedValue(undefined);
  secureStore.deleteItemAsync.mockResolvedValue(undefined);
});

it.effect("getItem returns the stored string and null for a missing key", () =>
  Effect.gen(function* () {
    const storage = yield* MobileSecureStorage;

    secureStore.getItemAsync.mockResolvedValueOnce("token-value");
    expect(yield* storage.getItem("token")).toBe("token-value");
    expect(secureStore.getItemAsync).toHaveBeenLastCalledWith("token");

    secureStore.getItemAsync.mockResolvedValueOnce(null);
    expect(yield* storage.getItem("missing")).toBeNull();
    expect(secureStore.getItemAsync).toHaveBeenLastCalledWith("missing");
  }).pipe(Effect.provide(layer)),
);

it.effect("a failed read reports the read operation, the key and the cause", () =>
  Effect.gen(function* () {
    const storage = yield* MobileSecureStorage;
    secureStore.getItemAsync.mockRejectedValueOnce(failure);

    const error = yield* Effect.flip(storage.getItem("token"));

    expect(error).toBeInstanceOf(MobileSecureStorageError);
    expect(error.operation).toBe("read");
    expect(error.key).toBe("token");
    expect(error.cause).toBe(failure);
    expect(error.message).toContain("read");
    expect(error.message).toContain("token");
  }).pipe(Effect.provide(layer)),
);

it.effect("setItem writes the pair and wraps a failed write", () =>
  Effect.gen(function* () {
    const storage = yield* MobileSecureStorage;

    yield* storage.setItem("token", "value");
    expect(secureStore.setItemAsync).toHaveBeenCalledWith("token", "value");

    secureStore.setItemAsync.mockRejectedValueOnce(failure);
    const error = yield* Effect.flip(storage.setItem("token", "value"));

    expect(error).toBeInstanceOf(MobileSecureStorageError);
    expect(error.operation).toBe("write");
    expect(error.key).toBe("token");
    expect(error.cause).toBe(failure);
  }).pipe(Effect.provide(layer)),
);

it.effect("removeItem deletes the key and wraps a failed delete", () =>
  Effect.gen(function* () {
    const storage = yield* MobileSecureStorage;

    yield* storage.removeItem("token");
    expect(secureStore.deleteItemAsync).toHaveBeenCalledWith("token");

    secureStore.deleteItemAsync.mockRejectedValueOnce(failure);
    const error = yield* Effect.flip(storage.removeItem("token"));

    expect(error).toBeInstanceOf(MobileSecureStorageError);
    expect(error.operation).toBe("delete");
    expect(error.key).toBe("token");
    expect(error.cause).toBe(failure);
  }).pipe(Effect.provide(layer)),
);

it.effect("a success never fails and a failure never succeeds", () =>
  Effect.gen(function* () {
    const storage = yield* MobileSecureStorage;

    expect(Exit.isSuccess(yield* Effect.exit(storage.setItem("token", "value")))).toBe(true);

    secureStore.getItemAsync.mockRejectedValueOnce(failure);
    expect(Exit.isFailure(yield* Effect.exit(storage.getItem("token")))).toBe(true);
  }).pipe(Effect.provide(layer)),
);
