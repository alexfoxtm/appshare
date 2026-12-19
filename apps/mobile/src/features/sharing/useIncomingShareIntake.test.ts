/**
 * Incoming share intake wiring: launch and foreground receipts, the busy guard,
 * pending payload retention, server config selection and re-subscription, error
 * recovery, and the file reader handed to the model.
 */

import * as NodeModule from "node:module";
import { act, createElement, type ReactNode } from "react";
import { afterEach, beforeEach, expect, it, vi } from "vite-plus/test";

type TestServerConfig = {
  readonly environment: {
    readonly capabilities: {
      readonly fileAttachments?: { readonly maxUploadBytes: number };
    };
  };
};

type CapturedFileReader = {
  readBase64(uri: string): Promise<string>;
  removeOwnedFile(uri: string): Promise<void> | void;
  persistFile?(uri: string, name: string): Promise<string>;
  readSize?(uri: string): Promise<number | null>;
};

type CapturedInput = {
  readonly payloads: ReadonlyArray<unknown>;
  readonly resolvedPayloads: ReadonlyArray<unknown>;
  readonly fileReader: CapturedFileReader;
  readonly id: string;
  readonly createdAt: string;
  readonly serverConfig: TestServerConfig | null;
};

const configA: TestServerConfig = {
  environment: { capabilities: { fileAttachments: { maxUploadBytes: 1024 } } },
};
const configB: TestServerConfig = { environment: { capabilities: {} } };

const mocks = vi.hoisted(() => ({
  configs: new Map() as ReadonlyMap<string, TestServerConfig>,
  sharedPayloads: [] as ReadonlyArray<unknown>,
  resolvedPayloads: [] as ReadonlyArray<unknown>,
  getPayloads: vi.fn<() => ReadonlyArray<unknown>>(),
  getResolved: vi.fn<() => Promise<ReadonlyArray<unknown>>>(),
  clear: vi.fn<() => void>(),
  receive: vi.fn<(input: CapturedInput) => Promise<{ readonly status: string }>>(),
  addEventListener:
    vi.fn<(event: string, listener: (state: string) => void) => { remove(): void }>(),
  listeners: [] as Array<(state: string) => void>,
  removals: 0,
  fileBase64: vi.fn<(uri: string) => Promise<string>>(),
  fileSize: undefined as number | null | undefined,
  persist: vi.fn<(uri: string, name: string) => Promise<string>>(),
}));

vi.mock("react-native", () => ({
  AppState: {
    addEventListener: (event: string, listener: (state: string) => void) =>
      mocks.addEventListener(event, listener),
  },
}));

vi.mock("../../state/entities", () => ({
  useServerConfigs: () => mocks.configs,
}));

vi.mock("expo-sharing", () => ({
  getSharedPayloads: () => mocks.getPayloads(),
  getResolvedSharedPayloadsAsync: () => mocks.getResolved(),
  clearSharedPayloads: () => mocks.clear(),
}));

vi.mock("expo-file-system", () => ({
  File: class {
    readonly uri: string;

    constructor(uri: string) {
      this.uri = uri;
    }

    get size() {
      return mocks.fileSize;
    }

    base64() {
      return mocks.fileBase64(this.uri);
    }
  },
}));

vi.mock("../../lib/composerImages", () => ({
  persistComposerAttachmentFile: (uri: string, name: string) => mocks.persist(uri, name),
}));

vi.mock("./incoming-share-intake", () => ({
  receiveIncomingShare: (input: CapturedInput) => mocks.receive(input),
}));

import { useIncomingShareIntake } from "./useIncomingShareIntake";

const { createRoot } = NodeModule.createRequire(import.meta.url)("react-dom/client") as {
  createRoot(container: Element): {
    render(children: ReactNode): void;
    unmount(): void;
  };
};

let root: ReturnType<typeof createRoot>;
let mounted = false;

function Probe() {
  useIncomingShareIntake();
  return null;
}

async function flush() {
  for (let turn = 0; turn < 30; turn += 1) await Promise.resolve();
}

async function mount(configs: ReadonlyMap<string, TestServerConfig> = new Map()) {
  mocks.configs = configs;
  await act(async () => {
    root.render(createElement(Probe));
    await flush();
  });
  mounted = true;
}

async function rerender(configs: ReadonlyMap<string, TestServerConfig>) {
  mocks.configs = configs;
  await act(async () => {
    root.render(createElement(Probe));
    await flush();
  });
}

async function emitAppState(state: string) {
  await act(async () => {
    for (const listener of mocks.listeners.slice()) listener(state);
    await flush();
  });
}

async function dispose() {
  if (!mounted) return;
  mounted = false;
  await act(async () => root.unmount());
}

function lastInput(): CapturedInput {
  const call = mocks.receive.mock.calls.at(-1);
  expect(call).toBeDefined();
  return call![0];
}

async function mountAndCaptureFileReader(): Promise<CapturedFileReader> {
  mocks.sharedPayloads = [{ shareType: "file", value: "file:///tmp/a.txt" }];
  await mount();
  return lastInput().fileReader;
}

beforeEach(() => {
  mocks.configs = new Map();
  mocks.sharedPayloads = [];
  mocks.resolvedPayloads = [];
  mocks.listeners.length = 0;
  mocks.removals = 0;
  mocks.fileSize = undefined;
  mocks.getPayloads.mockReset();
  mocks.getPayloads.mockImplementation(() => mocks.sharedPayloads);
  mocks.getResolved.mockReset();
  mocks.getResolved.mockImplementation(async () => mocks.resolvedPayloads);
  mocks.clear.mockReset();
  mocks.receive.mockReset();
  mocks.receive.mockResolvedValue({ status: "accepted" });
  mocks.addEventListener.mockReset();
  mocks.addEventListener.mockImplementation((_event, listener) => {
    mocks.listeners.push(listener);
    return {
      remove: () => {
        mocks.removals += 1;
        const index = mocks.listeners.indexOf(listener);
        if (index >= 0) mocks.listeners.splice(index, 1);
      },
    };
  });
  mocks.fileBase64.mockReset();
  mocks.fileBase64.mockImplementation(async (uri) => `base64:${uri}`);
  mocks.persist.mockReset();
  mocks.persist.mockImplementation(async (uri) => `saved:${uri}`);

  const document = { nodeType: 9, addEventListener() {}, removeEventListener() {} };
  const container = {
    nodeType: 1,
    tagName: "DIV",
    namespaceURI: "http://www.w3.org/1999/xhtml",
    ownerDocument: document,
    addEventListener() {},
    removeEventListener() {},
  };
  vi.stubGlobal("document", document);
  vi.stubGlobal("window", { document, HTMLIFrameElement: EventTarget });
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  root = createRoot(container as unknown as HTMLElement);
});

afterEach(async () => {
  await dispose();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

it("does nothing when the platform reports no shared payloads", async () => {
  await mount();
  expect(mocks.getPayloads).toHaveBeenCalledTimes(1);
  expect(mocks.getResolved).not.toHaveBeenCalled();
  expect(mocks.receive).not.toHaveBeenCalled();
  expect(mocks.clear).not.toHaveBeenCalled();
  expect(mocks.addEventListener).toHaveBeenCalledTimes(1);
});

it.each([
  ["accepted", true],
  ["refused", true],
  ["pending", false],
] as const)(
  "clears shared payloads after a %s outcome only when settled",
  async (status, clears) => {
    mocks.sharedPayloads = [{ shareType: "text", value: "hello" }];
    mocks.resolvedPayloads = [{ shareType: "text", value: "hello" }];
    mocks.receive.mockResolvedValue({ status });

    await mount();

    const input = lastInput();
    expect(input.payloads).toBe(mocks.sharedPayloads);
    expect(input.resolvedPayloads).toBe(mocks.resolvedPayloads);
    expect(input.id).toMatch(/^share-\d+$/);
    expect(Number.isNaN(Date.parse(input.createdAt))).toBe(false);
    expect(input.serverConfig).toBeNull();
    expect(mocks.clear).toHaveBeenCalledTimes(clears ? 1 : 0);
  },
);

it("ignores a foreground receipt while one is still in flight", async () => {
  mocks.sharedPayloads = [{ shareType: "text", value: "hello" }];
  let settleReceive!: (outcome: { status: string }) => void;
  mocks.receive.mockImplementation(
    () =>
      new Promise((resolve) => {
        settleReceive = resolve;
      }),
  );

  await mount();
  expect(mocks.receive).toHaveBeenCalledTimes(1);

  await emitAppState("active");
  expect(mocks.getPayloads).toHaveBeenCalledTimes(1);
  expect(mocks.receive).toHaveBeenCalledTimes(1);

  await act(async () => {
    settleReceive({ status: "accepted" });
    await flush();
  });
  expect(mocks.clear).toHaveBeenCalledTimes(1);

  mocks.receive.mockResolvedValue({ status: "accepted" });
  await emitAppState("active");
  expect(mocks.getPayloads).toHaveBeenCalledTimes(2);
  expect(mocks.receive).toHaveBeenCalledTimes(2);
});

it.each(["background", "inactive", "unknown"] as const)(
  "does not receive on the %s app state",
  async (state) => {
    mocks.sharedPayloads = [{ shareType: "text", value: "hello" }];
    await mount();
    expect(mocks.receive).toHaveBeenCalledTimes(1);

    await emitAppState(state);
    expect(mocks.receive).toHaveBeenCalledTimes(1);
    expect(mocks.getPayloads).toHaveBeenCalledTimes(1);
  },
);

it("logs a failed receipt and can receive again once it settles", async () => {
  mocks.sharedPayloads = [{ shareType: "text", value: "hello" }];
  const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
  const failure = new Error("sharing unavailable");
  mocks.receive.mockRejectedValueOnce(failure);

  await mount();
  expect(warn).toHaveBeenCalledWith("[incoming-share] could not receive a share", failure);
  expect(mocks.clear).not.toHaveBeenCalled();

  mocks.receive.mockResolvedValue({ status: "accepted" });
  await emitAppState("active");
  expect(mocks.receive).toHaveBeenCalledTimes(2);
  expect(mocks.clear).toHaveBeenCalledTimes(1);
});

it("removes the app-state subscription on unmount", async () => {
  await mount();
  expect(mocks.listeners).toHaveLength(1);

  await dispose();
  expect(mocks.removals).toBe(1);
  expect(mocks.listeners).toHaveLength(0);
});

const configCases: ReadonlyArray<
  readonly [string, ReadonlyMap<string, TestServerConfig>, TestServerConfig | null]
> = [
  ["an empty server map", new Map(), null],
  [
    "the first server config",
    new Map([
      ["b", configB],
      ["a", configA],
    ]),
    configB,
  ],
];

it.each(configCases)("passes %s to intake", async (_name, configs, expected) => {
  mocks.sharedPayloads = [{ shareType: "text", value: "hello" }];
  await mount(configs);
  expect(lastInput().serverConfig).toBe(expected);
});

it("re-subscribes only when a server config becomes available and reads the latest config", async () => {
  mocks.sharedPayloads = [{ shareType: "text", value: "hello" }];
  await mount(new Map());
  expect(lastInput().serverConfig).toBeNull();
  expect(mocks.addEventListener).toHaveBeenCalledTimes(1);
  expect(mocks.removals).toBe(0);

  await rerender(new Map([["env", configA]]));
  expect(mocks.removals).toBe(1);
  expect(mocks.addEventListener).toHaveBeenCalledTimes(2);
  expect(mocks.receive).toHaveBeenCalledTimes(2);
  expect(lastInput().serverConfig).toBe(configA);

  await rerender(new Map([["env", configB]]));
  expect(mocks.removals).toBe(1);
  expect(mocks.addEventListener).toHaveBeenCalledTimes(2);
  expect(mocks.receive).toHaveBeenCalledTimes(2);

  await emitAppState("active");
  expect(mocks.receive).toHaveBeenCalledTimes(3);
  expect(lastInput().serverConfig).toBe(configB);
});

it("reads base64 and persists shared files through the app's helpers", async () => {
  const reader = await mountAndCaptureFileReader();

  await expect(reader.readBase64("file:///tmp/a.txt")).resolves.toBe("base64:file:///tmp/a.txt");
  expect(mocks.fileBase64).toHaveBeenCalledWith("file:///tmp/a.txt");

  mocks.persist.mockResolvedValueOnce("file:///saved/a.txt");
  await expect(reader.persistFile!("file:///tmp/a.txt", "a.txt")).resolves.toBe(
    "file:///saved/a.txt",
  );
  expect(mocks.persist).toHaveBeenCalledWith("file:///tmp/a.txt", "a.txt");

  await expect(reader.removeOwnedFile("file:///tmp/a.txt")).resolves.toBeUndefined();
});

it.each([
  ["a known size", 42, 42],
  ["a null size", null, null],
  ["an unknown size", undefined, null],
] as const)("readSize reports %s", async (_name, size, expected) => {
  mocks.fileSize = size;
  const reader = await mountAndCaptureFileReader();
  await expect(reader.readSize!("file:///tmp/a.txt")).resolves.toBe(expected);
});
