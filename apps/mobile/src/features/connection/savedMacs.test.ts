import { expect, it } from "vite-plus/test";

import { beginView, consumeView } from "./savedMacs";

const row = {
  macId: "0123456789ABCDEF", name: "Studio", source: "wifi", state: "saved", revision: "r1",
} as const;

it("consumes the displayed revision once, never a restored route", () => {
  const selection = beginView(row);
  expect(selection).toEqual({ macId: row.macId, revision: "r1" });
  expect(consumeView({ ...selection })).toBe(false);
  expect(consumeView(selection)).toBe(true);
  expect(consumeView(selection)).toBe(false);
});

it("refuses the old selection after a same-ID replacement", () => {
  const stale = beginView(row);
  const current = beginView({ ...row, revision: "r2" });
  expect(consumeView(stale)).toBe(false);
  expect(consumeView(current)).toBe(true);
});
