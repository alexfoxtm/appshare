/**
 * Pins how the installation's DPoP key is loaded, validated and prewarmed:
 * stored JWK coordinates must be canonical 32-byte values, a stored key is
 * only trusted when the native P-256 check agrees, and a prewarmed launch
 * read is only trusted when it succeeded.
 */

import { describe, expect, it } from "@effect/vitest";
import * as Digest from "effect/crypto/Digest";
import * as Effect from "effect/Effect";
import * as Base64Url from "effect/encoding/Base64Url";
import { beforeEach, vi } from "vite-plus/test";

const harness = vi.hoisted(() => ({
  native: {
    generateDpopKey: vi.fn(),
    dpopKeyMatches: vi.fn(),
    signDpop: vi.fn(),
  },
  secureStore: {
    getItemAsync: vi.fn(),
    setItemAsync: vi.fn(),
    deleteItemAsync: vi.fn(),
  },
  digest: vi.fn(),
  getRandomBytes: vi.fn((length: number) => new Uint8Array(length)),
}));

vi.mock("expo", () => ({ requireNativeModule: () => harness.native }));
vi.mock("expo-crypto", () => ({
  // Deliberately unlike the Effect names: a mapping that forwards the name instead of the
  // enum member fails these pins.
  CryptoDigestAlgorithm: {
    MD5: "expo:MD5",
    SHA1: "expo:SHA-1",
    SHA256: "expo:SHA-256",
    SHA384: "expo:SHA-384",
    SHA512: "expo:SHA-512",
  },
  digest: harness.digest,
  getRandomBytes: harness.getRandomBytes,
}));
vi.mock("expo-secure-store", () => harness.secureStore);
vi.mock("gt-react-native", () => ({
  msg: (message: string) => message,
  mFallback: (message: string) => message,
  getCurrentMessages: () => null,
}));

type DpopModule = typeof import("./dpop");

const STORAGE_KEY = "t3code.cloud.dpop-proof-key";
const INVALID_STORED_KEY = "Stored DPoP proof key is invalid.";

const coordinateX = new Uint8Array(32).fill(1);
const coordinateY = new Uint8Array(32).fill(2);
const privateScalar = new Uint8Array(32).fill(3);
const publicJwk = {
  kty: "EC" as const,
  crv: "P-256" as const,
  x: Base64Url.encode(coordinateX),
  y: Base64Url.encode(coordinateY),
};
const privateJwk = { ...publicJwk, d: Base64Url.encode(privateScalar) };
const storedJson = JSON.stringify(privateJwk);

// 32-byte private scalar followed by the 65-byte uncompressed public point.
const generatedKeyBytes = () => {
  const key = new Uint8Array(97);
  key.set(privateScalar, 0);
  key[32] = 0x04;
  key.set(coordinateX, 33);
  key.set(coordinateY, 65);
  return key;
};

const uncompressedPublicKey = () => {
  const key = new Uint8Array(65);
  key[0] = 0x04;
  key.set(coordinateX, 1);
  key.set(coordinateY, 33);
  return key;
};

// The module keeps the prewarmed read in module state, so every case loads it fresh.
const loadDpop = Effect.promise((): Promise<DpopModule> => import("./dpop"));

const expectCloudDpopError = <A, E>(
  dpop: DpopModule,
  effect: Effect.Effect<A, E>,
  message: string,
) =>
  Effect.gen(function* () {
    const error = yield* Effect.flip(effect);
    expect(error).toBeInstanceOf(dpop.CloudDpopError);
    expect((error as { message: string }).message).toBe(message);
  });

beforeEach(() => {
  vi.resetModules();
  harness.native.generateDpopKey.mockReset();
  harness.native.dpopKeyMatches.mockReset();
  harness.native.signDpop.mockReset();
  harness.secureStore.getItemAsync.mockReset();
  harness.secureStore.setItemAsync.mockReset();
  harness.secureStore.setItemAsync.mockResolvedValue(undefined);
  harness.secureStore.deleteItemAsync.mockReset();
  harness.digest.mockReset();
  harness.getRandomBytes.mockReset();
  harness.getRandomBytes.mockImplementation((length: number) => new Uint8Array(length));
});

describe("DPoP stored key validation", () => {
  it.effect("rejects a stored coordinate that is not 32 bytes", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(
        JSON.stringify({ ...privateJwk, x: Base64Url.encode(new Uint8Array(31)) }),
      );
      harness.native.dpopKeyMatches.mockResolvedValue(true);
      const dpop = yield* loadDpop;

      yield* expectCloudDpopError(dpop, dpop.loadOrCreateDpopProofKeyPair(), INVALID_STORED_KEY);
      expect(harness.native.dpopKeyMatches).not.toHaveBeenCalled();
    }),
  );

  it.effect("rejects a stored coordinate that re-encodes to a different string", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(
        JSON.stringify({ ...privateJwk, x: Base64Url.encodePadded(coordinateX) }),
      );
      harness.native.dpopKeyMatches.mockResolvedValue(true);
      const dpop = yield* loadDpop;

      yield* expectCloudDpopError(dpop, dpop.loadOrCreateDpopProofKeyPair(), INVALID_STORED_KEY);
      expect(harness.native.dpopKeyMatches).not.toHaveBeenCalled();
    }),
  );

  it.effect("checks a stored key against the native key as 0x04 || x || y", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(storedJson);
      harness.native.dpopKeyMatches.mockResolvedValue(true);
      const dpop = yield* loadDpop;

      yield* dpop.loadOrCreateDpopProofKeyPair();

      expect(harness.native.dpopKeyMatches).toHaveBeenCalledTimes(1);
      expect(harness.native.dpopKeyMatches).toHaveBeenCalledWith(
        privateScalar,
        uncompressedPublicKey(),
      );
    }),
  );

  it.effect("returns the stored private JWK and its public half when the native key matches", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(storedJson);
      harness.native.dpopKeyMatches.mockResolvedValue(true);
      const dpop = yield* loadDpop;

      const pair = yield* dpop.loadOrCreateDpopProofKeyPair();

      expect(pair).toEqual({ privateJwk, publicJwk });
      expect(harness.native.generateDpopKey).not.toHaveBeenCalled();
    }),
  );

  it.effect("rejects a stored key the native check does not match", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(storedJson);
      harness.native.dpopKeyMatches.mockResolvedValue(false);
      const dpop = yield* loadDpop;

      yield* expectCloudDpopError(dpop, dpop.loadOrCreateDpopProofKeyPair(), INVALID_STORED_KEY);
    }),
  );

  it.effect("rejects stored JSON that is not a private JWK", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue("{not-json");
      const dpop = yield* loadDpop;

      yield* expectCloudDpopError(dpop, dpop.loadOrCreateDpopProofKeyPair(), INVALID_STORED_KEY);
    }),
  );

  it.effect("maps a storage read failure to CloudDpopError", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockRejectedValue(new Error("keychain locked"));
      const dpop = yield* loadDpop;

      yield* expectCloudDpopError(
        dpop,
        dpop.loadOrCreateDpopProofKeyPair(),
        "Could not read the DPoP proof key.",
      );
    }),
  );
});

describe("DPoP key generation", () => {
  it.effect("maps a native generation failure to CloudDpopError", () =>
    Effect.gen(function* () {
      harness.native.generateDpopKey.mockRejectedValue(new Error("native failure"));
      const dpop = yield* loadDpop;

      yield* expectCloudDpopError(
        dpop,
        dpop.generateDpopProofKeyPair(),
        "Could not generate the DPoP key pair.",
      );
    }),
  );

  it.effect("takes d from the first 32 bytes and the public point from the bytes after", () =>
    Effect.gen(function* () {
      harness.native.generateDpopKey.mockResolvedValue(generatedKeyBytes());
      const dpop = yield* loadDpop;

      const pair = yield* dpop.generateDpopProofKeyPair();

      expect(pair.privateJwk).toEqual(privateJwk);
      expect(pair.publicJwk).toEqual(publicJwk);
    }),
  );

  it.effect("rejects a generated public key of the wrong length", () =>
    Effect.gen(function* () {
      const key = new Uint8Array(96);
      key[32] = 0x04;
      harness.native.generateDpopKey.mockResolvedValue(key);
      const dpop = yield* loadDpop;

      yield* expectCloudDpopError(
        dpop,
        dpop.generateDpopProofKeyPair(),
        "Generated DPoP public key is invalid.",
      );
    }),
  );

  it.effect("rejects a generated public key without the uncompressed prefix", () =>
    Effect.gen(function* () {
      const key = generatedKeyBytes();
      key[32] = 0x05;
      harness.native.generateDpopKey.mockResolvedValue(key);
      const dpop = yield* loadDpop;

      yield* expectCloudDpopError(
        dpop,
        dpop.generateDpopProofKeyPair(),
        "Generated DPoP public key is invalid.",
      );
    }),
  );
});

describe("DPoP prewarm", () => {
  it.effect("reads once for repeated prewarm calls", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(storedJson);
      harness.native.dpopKeyMatches.mockResolvedValue(true);
      const dpop = yield* loadDpop;

      dpop.prewarmDpopProofKeyPair();
      dpop.prewarmDpopProofKeyPair();
      yield* dpop.loadOrCreateDpopProofKeyPair();

      expect(harness.secureStore.getItemAsync).toHaveBeenCalledTimes(1);
    }),
  );

  it.effect("uses a successful prewarmed read instead of reading storage again", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(storedJson);
      harness.native.dpopKeyMatches.mockResolvedValue(true);
      const dpop = yield* loadDpop;

      dpop.prewarmDpopProofKeyPair();
      const pair = yield* dpop.loadOrCreateDpopProofKeyPair();

      expect(pair).toEqual({ privateJwk, publicJwk });
      expect(harness.secureStore.getItemAsync).toHaveBeenCalledTimes(1);
    }),
  );

  it.effect("ignores a failed prewarmed read and reads storage again", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync
        .mockRejectedValueOnce(new Error("keychain locked until first unlock"))
        .mockResolvedValueOnce(storedJson);
      harness.native.dpopKeyMatches.mockResolvedValue(true);
      const dpop = yield* loadDpop;

      dpop.prewarmDpopProofKeyPair();
      const pair = yield* dpop.loadOrCreateDpopProofKeyPair();

      expect(pair).toEqual({ privateJwk, publicJwk });
      expect(harness.secureStore.getItemAsync).toHaveBeenCalledTimes(2);
    }),
  );

  it.effect(
    "treats a missing stored value as a successful null read, generating without rereading",
    () =>
      Effect.gen(function* () {
        harness.secureStore.getItemAsync.mockResolvedValue(null);
        harness.native.generateDpopKey.mockResolvedValue(generatedKeyBytes());
        const dpop = yield* loadDpop;

        dpop.prewarmDpopProofKeyPair();
        const pair = yield* dpop.loadOrCreateDpopProofKeyPair();

        expect(pair).toEqual({ privateJwk, publicJwk });
        expect(harness.secureStore.getItemAsync).toHaveBeenCalledTimes(1);
        expect(harness.native.generateDpopKey).toHaveBeenCalledTimes(1);
      }),
  );

  it.effect("generates and stores a key when storage has none", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(null);
      harness.native.generateDpopKey.mockResolvedValue(generatedKeyBytes());
      const dpop = yield* loadDpop;

      const pair = yield* dpop.loadOrCreateDpopProofKeyPair();

      expect(pair).toEqual({ privateJwk, publicJwk });
      expect(harness.secureStore.setItemAsync).toHaveBeenCalledWith(STORAGE_KEY, storedJson);
    }),
  );

  it.effect("maps a store failure to CloudDpopError", () =>
    Effect.gen(function* () {
      harness.secureStore.getItemAsync.mockResolvedValue(null);
      harness.native.generateDpopKey.mockResolvedValue(generatedKeyBytes());
      harness.secureStore.setItemAsync.mockRejectedValue(new Error("no space"));
      const dpop = yield* loadDpop;

      yield* expectCloudDpopError(
        dpop,
        dpop.loadOrCreateDpopProofKeyPair(),
        "Could not store the DPoP proof key.",
      );
    }),
  );
});

describe("DPoP digest layer", () => {
  it.effect.each([
    { name: "MD5", algorithm: Digest.md5, expo: "expo:MD5" },
    { name: "SHA-1", algorithm: Digest.sha1, expo: "expo:SHA-1" },
    { name: "SHA-256", algorithm: Digest.sha256, expo: "expo:SHA-256" },
    { name: "SHA-384", algorithm: Digest.sha384, expo: "expo:SHA-384" },
    { name: "SHA-512", algorithm: Digest.sha512, expo: "expo:SHA-512" },
  ])("maps $name to $expo", ({ algorithm, expo }) =>
    Effect.gen(function* () {
      harness.digest.mockResolvedValue(new Uint8Array([9, 8, 7]).buffer);
      const dpop = yield* loadDpop;

      const output = yield* Effect.gen(function* () {
        const service = yield* Digest.Digest;
        return yield* service.digest(algorithm, new Uint8Array([1, 2, 3]));
      }).pipe(Effect.provide(dpop.layer));

      expect(output).toEqual(new Uint8Array([9, 8, 7]));
      expect(harness.digest).toHaveBeenCalledWith(expo, new Uint8Array([1, 2, 3]));
    }),
  );
});
