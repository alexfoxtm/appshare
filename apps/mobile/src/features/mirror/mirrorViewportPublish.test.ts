/**
 * The viewport coalescer: one publish per window carrying the newest value,
 * and a cancel that drops the buffer instead of letting a stale value land.
 */

import { expect, it, vi } from "vite-plus/test";

import type { Viewport } from "../../../modules/appshare-mirror/src/index.ts";
import { createViewportPublisher, MIRROR_VIEWPORT_PUBLISH_MS } from "./mirrorViewportPublish.ts";

const viewport = (zoom: number) => ({ zoom }) as Viewport;

it("publishes one value per window: the newest of N records", () => {
  vi.useFakeTimers();
  try {
    const publish = vi.fn();
    const publisher = createViewportPublisher(publish);
    for (let zoom = 1; zoom <= 5; zoom++) publisher.push(viewport(zoom));
    expect(publish).not.toHaveBeenCalled();
    vi.advanceTimersByTime(MIRROR_VIEWPORT_PUBLISH_MS - 1);
    expect(publish).not.toHaveBeenCalled();
    vi.advanceTimersByTime(1);
    expect(publish).toHaveBeenCalledExactlyOnceWith(viewport(5));
    // The window is closed: the last value does not republish on its own.
    vi.advanceTimersByTime(MIRROR_VIEWPORT_PUBLISH_MS * 5);
    expect(publish).toHaveBeenCalledTimes(1);
  } finally {
    vi.useRealTimers();
  }
});

it("a gesture clear cancels the pending publish", () => {
  vi.useFakeTimers();
  try {
    const publish = vi.fn();
    const publisher = createViewportPublisher(publish);
    publisher.push(viewport(2));
    // The native view reports a gesture: the buffered value is no longer the
    // truth, so it must never publish.
    publisher.cancel();
    vi.advanceTimersByTime(MIRROR_VIEWPORT_PUBLISH_MS);
    expect(publish).not.toHaveBeenCalled();
    // The first settled report after the gesture opens its own window.
    publisher.push(viewport(3));
    vi.advanceTimersByTime(MIRROR_VIEWPORT_PUBLISH_MS);
    expect(publish).toHaveBeenCalledExactlyOnceWith(viewport(3));
  } finally {
    vi.useRealTimers();
  }
});

it("route retirement cancels the pending publish", () => {
  vi.useFakeTimers();
  try {
    const publish = vi.fn();
    const publisher = createViewportPublisher(publish);
    publisher.push(viewport(4));
    // Retirement runs the same cancel: nothing may publish into a route that
    // has already retired its view.
    publisher.cancel();
    vi.advanceTimersByTime(MIRROR_VIEWPORT_PUBLISH_MS);
    expect(publish).not.toHaveBeenCalled();
  } finally {
    vi.useRealTimers();
  }
});
