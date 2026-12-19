import { beforeEach, expect, it, vi } from "vite-plus/test";

interface Event {
  session: string;
  subscription: string;
  event: string;
}

interface Native {
  open: ReturnType<typeof vi.fn>;
  request: ReturnType<typeof vi.fn>;
  subscribe: ReturnType<typeof vi.fn>;
  unsubscribe: ReturnType<typeof vi.fn>;
  close: ReturnType<typeof vi.fn>;
  addListener: ReturnType<typeof vi.fn>;
}

const state = vi.hoisted(() => ({
  native: null as Native | null,
  handlers: [] as Array<{ listener: (event: Event) => void; removed: boolean }>,
  requires: 0,
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => {
    state.requires += 1;
    return state.native;
  },
}));

function makeNative(): Native {
  return {
    open: vi.fn(async () => '{"ok":true,"session":"S"}'),
    request: vi.fn(async () => ""),
    subscribe: vi.fn(),
    unsubscribe: vi.fn(),
    close: vi.fn(async () => ""),
    addListener: vi.fn((_event: string, listener: (event: Event) => void) => {
      const entry = { listener, removed: false };
      state.handlers.push(entry);
      return {
        remove: () => {
          entry.removed = true;
        },
      };
    }),
  };
}

// Every live listener sees the event, in the order it was added.
const emit = (event: { session: string; subscription: string; event?: string }) => {
  const full: Event = { event: "", ...event };
  for (const entry of state.handlers.slice()) if (!entry.removed) entry.listener(full);
};

const closed = (session: string) => ({ session, subscription: "", event: "session-closed" });

// The module keeps its cache and counters at module scope, so each case imports
// it fresh.
async function load() {
  vi.resetModules();
  return import("./appshare-link");
}

type Link = NonNullable<ReturnType<Awaited<ReturnType<typeof load>>["appShareLink"]>>;

// onClosed is optional on the shared interface; this transport always exposes it.
function onClosed(link: Link) {
  const handler = link.onClosed;
  if (handler === undefined) throw new Error("appshare-link must expose onClosed");
  return handler;
}

// Holds an open in flight until the case resolves it.
function deferredOpen() {
  let resolve!: (reply: string) => void;
  state.native?.open.mockReturnValueOnce(
    new Promise<string>((settle) => {
      resolve = settle;
    }),
  );
  return resolve;
}

beforeEach(() => {
  state.native = makeNative();
  state.handlers.length = 0;
  state.requires = 0;
});

it("has no session without the native module, and asks for it once", async () => {
  state.native = null;
  const { appShareLink } = await load();

  expect(appShareLink()).toBeUndefined();
  expect(appShareLink()).toBeUndefined();
  expect(state.requires).toBe(1);
});

it("returns one session object however often it is asked", async () => {
  const { appShareLink } = await load();

  const link = appShareLink();
  expect(link).toBeDefined();
  expect(appShareLink()).toBe(link);
  expect(state.requires).toBe(1);
});

it("replays a close once, to the first listener only", async () => {
  const { appShareLink } = await load();
  const link = appShareLink()!;
  const wait = onClosed(link);
  const a = vi.fn();
  const b = vi.fn();

  await link.open("x");
  emit(closed("S"));
  wait("S", a);
  wait("S", b);

  expect(a).toHaveBeenCalledTimes(1);
  expect(b).not.toHaveBeenCalled();
});

it("delivers a close that raced an open to a listener already waiting", async () => {
  const { appShareLink } = await load();
  const link = appShareLink()!;
  const wait = onClosed(link);
  const a = vi.fn();
  const b = vi.fn();

  wait("S", a);
  const resolve = deferredOpen();
  const opening = link.open("x");
  emit(closed("S"));
  resolve('{"ok":true,"session":"S"}');
  await opening;
  wait("S", b);

  expect(a).toHaveBeenCalledTimes(1);
  expect(b).not.toHaveBeenCalled();
});

it("drops early events left over after the last open settles", async () => {
  const { appShareLink } = await load();
  const link = appShareLink()!;
  const wait = onClosed(link);
  const a = vi.fn();
  const b = vi.fn();

  const resolve = deferredOpen();
  const opening = link.open("x");
  emit(closed("S"));
  emit(closed("T"));
  resolve('{"ok":true,"session":"S"}');
  await opening;
  wait("S", a);
  wait("T", b);

  expect(a).toHaveBeenCalledTimes(1);
  expect(b).not.toHaveBeenCalled();
});

it("ignores a delayed event for a closed session", async () => {
  const { appShareLink } = await load();
  const link = appShareLink()!;
  const wait = onClosed(link);
  const a = vi.fn();

  await link.open("x");
  await link.close("S");
  emit(closed("S"));
  wait("S", a);

  expect(a).not.toHaveBeenCalled();
});

it("drops a queued replay when the session closes first", async () => {
  const { appShareLink } = await load();
  const link = appShareLink()!;
  const wait = onClosed(link);
  const a = vi.fn();

  await link.open("x");
  emit(closed("S"));
  await link.close("S");
  wait("S", a);

  expect(a).not.toHaveBeenCalled();
});

it("delivers a subscription event only to its own session and id", async () => {
  const { appShareLink } = await load();
  const link = appShareLink()!;
  const a = vi.fn();

  link.subscribe("S", "req", a);
  emit({ session: "S", subscription: "S:2" });
  emit({ session: "T", subscription: "S:1" });
  emit({ session: "S", subscription: "S:1", event: "hello" });

  expect(state.native?.subscribe).toHaveBeenCalledWith("S", "S:1", "req");
  expect(a).toHaveBeenCalledTimes(1);
  expect(a).toHaveBeenCalledWith("hello");
});

it("unsubscribes the native listener and stops delivering", async () => {
  const { appShareLink } = await load();
  const link = appShareLink()!;
  const a = vi.fn();

  const added = state.handlers.length;
  const off = link.subscribe("S", "req", a);
  off();
  emit({ session: "S", subscription: "S:1", event: "hello" });

  expect(state.native?.unsubscribe).toHaveBeenCalledWith("S", "S:1");
  expect(state.handlers[added]?.removed).toBe(true);
  expect(a).not.toHaveBeenCalled();
});

it("stops waiting for a listener that unsubscribed before the close", async () => {
  const { appShareLink } = await load();
  const link = appShareLink()!;
  const wait = onClosed(link);
  const a = vi.fn();
  const b = vi.fn();

  const offA = wait("S", a);
  wait("S", b);
  offA();
  await link.open("x");
  emit(closed("S"));

  expect(b).toHaveBeenCalledTimes(1);
  expect(a).not.toHaveBeenCalled();
});
