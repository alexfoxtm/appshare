import { expect, it } from "vite-plus/test";

import { acceptHomeFiles, beginSend, consumeSend } from "./sendFilesSelection";

const row = { macId: "mac-1", revision: "r1", name: "Studio" };

it("binds one owner to one press and consumes it once", () => {
  const selection = beginSend(row);
  expect(typeof selection.owner).toBe("number");
  expect(selection.owner).toBeGreaterThan(0);
  expect(selection.owner).toBeLessThanOrEqual(0x7ffffffe);
  expect(consumeSend(selection)).toBe(true);
  expect(consumeSend(selection)).toBe(false);
});

it("never reissues a press from a copied or restored selection", () => {
  const selection = beginSend(row);
  expect(consumeSend({ ...selection })).toBe(false);
  expect(consumeSend(null)).toBe(false);
  expect(consumeSend(selection)).toBe(true);
});

it("gives each press its own owner", () => {
  const first = beginSend(row);
  const second = beginSend(row);
  expect(second.owner).not.toBe(first.owner);
});

it("adopts the owner a drop already staged instead of minting another", () => {
  const staged = beginSend(row, 42);
  expect(staged.owner).toBe(42);
  expect(consumeSend(staged)).toBe(true);
  // An ordinary press after it still mints its own owner.
  expect(beginSend(row).owner).not.toBe(42);
});

it("carries a dropped file set only when one was staged", () => {
  expect(beginSend(row).dropToken).toBeUndefined();
  expect(beginSend({ ...row, dropToken: "drop-1" }).dropToken).toBe("drop-1");
});

it("accepts a snapshot only from this open run's owner", () => {
  const selection = beginSend(row);
  const event = { owner: selection.owner, link: "ready" as const, sending: false, items: [] };
  expect(acceptHomeFiles(selection.owner, true, event)).toBe(event);
  expect(acceptHomeFiles(selection.owner, false, event)).toBeNull();
  expect(acceptHomeFiles(selection.owner + 1, true, event)).toBeNull();
});
