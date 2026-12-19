/**
 * The clipboard write observer is the module-level listener set that pending
 * async copies subscribe to, so the start of a new clipboard write can cancel
 * them. A wrong unsubscribe either leaks a listener for the life of the
 * process or drops another copy's cancel. The set is module state, so every
 * case starts from a fresh module.
 */

import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

type ClipboardWriteObserver = typeof import("./clipboardWriteObserver");

let observer: ClipboardWriteObserver;

beforeEach(async () => {
  vi.resetModules();
  observer = await import("./clipboardWriteObserver");
});

describe("clipboardWriteObserver", () => {
  it("does nothing when no listener is subscribed", () => {
    expect(() => observer.notifyClipboardWriteStart()).not.toThrow();
  });

  it("calls two listeners once each per notify, in subscription order", () => {
    const calls: string[] = [];
    observer.subscribeClipboardWriteStart(() => calls.push("first"));
    observer.subscribeClipboardWriteStart(() => calls.push("second"));

    observer.notifyClipboardWriteStart();
    expect(calls).toEqual(["first", "second"]);

    observer.notifyClipboardWriteStart();
    expect(calls).toEqual(["first", "second", "first", "second"]);
  });

  it("stops later notifies after unsubscribe, and unsubscribing twice is safe", () => {
    const listener = vi.fn();
    const unsubscribe = observer.subscribeClipboardWriteStart(listener);

    observer.notifyClipboardWriteStart();
    expect(listener).toHaveBeenCalledTimes(1);

    unsubscribe();
    observer.notifyClipboardWriteStart();
    expect(listener).toHaveBeenCalledTimes(1);

    expect(() => unsubscribe()).not.toThrow();
    observer.notifyClipboardWriteStart();
    expect(listener).toHaveBeenCalledTimes(1);
  });

  it("stores the same listener once, so one notify calls it once and one unsubscribe removes it", () => {
    const listener = vi.fn();
    const unsubscribe = observer.subscribeClipboardWriteStart(listener);
    observer.subscribeClipboardWriteStart(listener);

    observer.notifyClipboardWriteStart();
    expect(listener).toHaveBeenCalledTimes(1);

    unsubscribe();
    observer.notifyClipboardWriteStart();
    expect(listener).toHaveBeenCalledTimes(1);
  });

  it("leaves the other listeners subscribed when one unsubscribes", () => {
    const kept = vi.fn();
    const dropped = vi.fn();
    observer.subscribeClipboardWriteStart(kept);
    const unsubscribeDropped = observer.subscribeClipboardWriteStart(dropped);

    unsubscribeDropped();
    observer.notifyClipboardWriteStart();

    expect(dropped).not.toHaveBeenCalled();
    expect(kept).toHaveBeenCalledTimes(1);
  });

  it("does not break the current pass when a listener subscribes another, and the next notify calls both", () => {
    const late = vi.fn();
    const first = vi.fn(() => {
      observer.subscribeClipboardWriteStart(late);
    });
    observer.subscribeClipboardWriteStart(first);

    expect(() => observer.notifyClipboardWriteStart()).not.toThrow();
    expect(first).toHaveBeenCalledTimes(1);

    observer.notifyClipboardWriteStart();
    expect(first).toHaveBeenCalledTimes(2);
    expect(late).toHaveBeenCalled();
  });
});
