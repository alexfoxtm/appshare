import { afterEach, expect, it, vi } from "vite-plus/test";

type DecoderArgs = ConstructorParameters<typeof TextDecoder>;

const originalTextDecoder = globalThis.TextDecoder;

afterEach(() => {
  globalThis.TextDecoder = originalTextDecoder;
  vi.doUnmock("@exodus/bytes/encoding.js");
  vi.resetModules();
});

// The polyfill runs at import: it wraps whatever global decoder is installed then.
async function importPolyfill(
  native: typeof TextDecoder,
  spec?: typeof TextDecoder,
): Promise<typeof TextDecoder> {
  globalThis.TextDecoder = native;
  if (spec) vi.doMock("@exodus/bytes/encoding.js", () => ({ TextDecoder: spec }));
  await import("./text-decoder-polyfill");
  return globalThis.TextDecoder;
}

function construct(decoder: typeof TextDecoder, ...args: DecoderArgs): TextDecoder {
  return new decoder(...args);
}

function stubDecoder(
  calls: Array<DecoderArgs>,
  decode: () => string,
  onConstruct?: (args: DecoderArgs) => void,
): typeof TextDecoder {
  return class StubTextDecoder {
    constructor(...args: DecoderArgs) {
      calls.push(args);
      onConstruct?.(args);
    }
    decode() {
      return decode();
    }
  } as unknown as typeof TextDecoder;
}

it("decodes natively and never constructs the fallback when the native decoder accepts", async () => {
  const nativeCalls: Array<DecoderArgs> = [];
  const specCalls: Array<DecoderArgs> = [];
  const Polyfilled = await importPolyfill(
    stubDecoder(nativeCalls, () => "native"),
    stubDecoder(specCalls, () => "spec"),
  );

  const decoder = new Polyfilled("gb18030");

  expect(decoder.decode()).toBe("native");
  expect(nativeCalls).toEqual([["gb18030"]]);
  expect(specCalls).toEqual([]);
});

it("constructs the fallback with the same arguments and returns its result when the native decoder throws", async () => {
  const specCalls: Array<DecoderArgs> = [];
  const Polyfilled = await importPolyfill(
    stubDecoder(
      [],
      () => "native",
      () => {
        throw new RangeError("Unsupported encoding: gb18030");
      },
    ),
    stubDecoder(specCalls, () => "spec"),
  );

  const decoder = new Polyfilled("gb18030", { fatal: true });

  expect(decoder.decode()).toBe("spec");
  expect(specCalls).toEqual([["gb18030", { fatal: true }]]);
});

it("rethrows the native error, not the fallback error, when both decoders throw", async () => {
  const nativeError = new Error("native rejected the label");
  const specError = new Error("spec rejected the label");
  const specCalls: Array<DecoderArgs> = [];
  const Polyfilled = await importPolyfill(
    stubDecoder(
      [],
      () => "native",
      () => {
        throw nativeError;
      },
    ),
    stubDecoder(
      specCalls,
      () => "spec",
      () => {
        throw specError;
      },
    ),
  );

  let thrown: unknown;
  try {
    construct(Polyfilled, "gb18030");
  } catch (error) {
    thrown = error;
  }

  expect(thrown).toBe(nativeError);
  expect(specCalls).toHaveLength(1);
});

const argumentCases = [
  ["no arguments", []],
  ["an encoding alone", ["utf-8"]],
  ["an encoding with fatal and ignoreBOM", ["utf-8", { fatal: true, ignoreBOM: true }]],
] as const;

it.each(argumentCases)("passes %s to the native decoder unchanged", async (_name, args) => {
  const nativeCalls: Array<DecoderArgs> = [];
  const specCalls: Array<DecoderArgs> = [];
  const Polyfilled = await importPolyfill(
    stubDecoder(nativeCalls, () => "native"),
    stubDecoder(specCalls, () => "spec"),
  );
  const passed = [...args] as DecoderArgs;

  expect(construct(Polyfilled, ...passed).decode()).toBe("native");

  expect(nativeCalls).toEqual([passed]);
  expect(nativeCalls[0]).toHaveLength(passed.length);
  expect(specCalls).toEqual([]);
});

it.each(argumentCases)("passes %s to the fallback decoder unchanged", async (_name, args) => {
  const specCalls: Array<DecoderArgs> = [];
  const Polyfilled = await importPolyfill(
    stubDecoder(
      [],
      () => "native",
      () => {
        throw new RangeError("unsupported");
      },
    ),
    stubDecoder(specCalls, () => "spec"),
  );
  const passed = [...args] as DecoderArgs;

  expect(construct(Polyfilled, ...passed).decode()).toBe("spec");

  expect(specCalls).toEqual([passed]);
  expect(specCalls[0]).toHaveLength(passed.length);
});

it("decodes GBK bytes the native decoder refused", async () => {
  const Polyfilled = await importPolyfill(
    stubDecoder(
      [],
      () => "native",
      (args) => {
        if (args[0] === "gb18030") throw new RangeError("Unsupported encoding: gb18030");
      },
    ),
  );

  const decoder = new Polyfilled("gb18030");

  // "Hi 你好" encoded as GBK.
  expect(decoder.decode(Uint8Array.from([0x48, 0x69, 0x20, 0xc4, 0xe3, 0xba, 0xc3]))).toBe(
    "Hi 你好",
  );
});

it("installs a proxy over the decoder that was present at import", async () => {
  const atImportCalls: Array<DecoderArgs> = [];
  const laterCalls: Array<DecoderArgs> = [];
  const AtImport = stubDecoder(atImportCalls, () => "at import");
  const Later = stubDecoder(laterCalls, () => "later");

  const installed = await importPolyfill(
    AtImport,
    stubDecoder([], () => "spec"),
  );

  expect(globalThis.TextDecoder).toBe(installed);
  expect(installed).not.toBe(AtImport);

  globalThis.TextDecoder = Later;
  const decoder = new installed();

  expect(decoder.decode()).toBe("at import");
  expect(atImportCalls).toHaveLength(1);
  expect(laterCalls).toEqual([]);
});
