/**
 * Vectors for `capsuleIdentity`: capsule-width inputs from real panes (a 360
 * phone's 328, a 393 phone's 361, the 560 iPad cap), with Fit and Spaces
 * present and absent. The phone keeps a name whenever one fits, the wide
 * layout tops the name out at the token cap, and large type drops it before
 * the Disconnect word loses its room.
 *
 * Behaviour only: no source-text assertions.
 */

import { expect, test } from "vite-plus/test";

import { capsuleIdentity } from "./mirrorCapsuleModel.ts";

test("a pane keeps the name it can afford beside Fit, Spaces and Disconnect", () => {
  // 360 pt phone without Fit: the whole short name fits.
  expect(
    capsuleIdentity({
      width: 328,
      fontScale: 1,
      name: "Safari",
      fitAvailable: false,
      spaces: false,
    }),
  ).toEqual({ mode: "full", nameMaxWidth: 83 });
  // 393 pt phone with Fit: the name is capped at what is left, not at 128.
  expect(
    capsuleIdentity({
      width: 361,
      fontScale: 1,
      name: "Visual Studio Code",
      fitAvailable: true,
      spaces: false,
    }),
  ).toEqual({ mode: "short", nameMaxWidth: 52 });
  // iPad cap with Fit and Spaces: the token cap still bounds the name.
  expect(
    capsuleIdentity({
      width: 560,
      fontScale: 1,
      name: "Visual Studio Code",
      fitAvailable: true,
      spaces: true,
    }),
  ).toEqual({ mode: "short", nameMaxWidth: 128 });
});

test("the name never crowds Disconnect and drops at large type", () => {
  // 328 with Fit has no room for a useful name beside the Disconnect word.
  expect(
    capsuleIdentity({
      width: 328,
      fontScale: 1,
      name: "Visual Studio Code",
      fitAvailable: true,
      spaces: false,
    }),
  ).toEqual({ mode: "icon", nameMaxWidth: null });
  // A long name at the widest pane is short, never uncapped full.
  expect(
    capsuleIdentity({
      width: 560,
      fontScale: 1,
      name: "A very long application name indeed",
      fitAvailable: false,
      spaces: false,
    }),
  ).toEqual({ mode: "short", nameMaxWidth: 128 });
  // AX1: state words win over the name.
  expect(
    capsuleIdentity({
      width: 560,
      fontScale: 2,
      name: "Visual Studio Code",
      fitAvailable: true,
      spaces: true,
    }),
  ).toEqual({ mode: "icon", nameMaxWidth: null });
});

test("keyboard and zoom chips shorten the name before Disconnect loses room", () => {
  // iPad cap with the Keyboard switch and zoom expander: still one line.
  expect(
    capsuleIdentity({
      width: 560,
      fontScale: 1,
      name: "Visual Studio Code",
      fitAvailable: true,
      spaces: false,
      keyboard: true,
      zoomToggle: true,
    }),
  ).toEqual({ mode: "short", nameMaxWidth: 91 });
  // The 360 phone cannot keep a useful name beside both; the icon remains.
  expect(
    capsuleIdentity({
      width: 328,
      fontScale: 1,
      name: "Visual Studio Code",
      fitAvailable: true,
      spaces: false,
      keyboard: true,
      zoomToggle: true,
    }),
  ).toEqual({ mode: "icon", nameMaxWidth: null });
  // AX1.5 drops the name regardless of the extra chips.
  expect(
    capsuleIdentity({
      width: 560,
      fontScale: 1.5,
      name: "Safari",
      fitAvailable: false,
      spaces: false,
      keyboard: true,
      zoomToggle: true,
    }),
  ).toEqual({ mode: "icon", nameMaxWidth: null });
});

test("the input-mode switch takes its room before the name", () => {
  // 393 phone with Fit and the switch: no useful name left beside Disconnect.
  expect(
    capsuleIdentity({
      width: 361,
      fontScale: 1,
      name: "Safari",
      fitAvailable: true,
      spaces: false,
      inputMode: true,
    }),
  ).toEqual({ mode: "icon", nameMaxWidth: null });
  // iPad cap without Fit: the name still tops out at the token cap.
  expect(
    capsuleIdentity({
      width: 560,
      fontScale: 1,
      name: "Visual Studio Code",
      fitAvailable: false,
      spaces: false,
      inputMode: true,
    }),
  ).toEqual({ mode: "short", nameMaxWidth: 128 });
  // AX1.5 keeps its state words and drops the name even with only the switch.
  expect(
    capsuleIdentity({
      width: 560,
      fontScale: 1.5,
      name: "Safari",
      fitAvailable: false,
      spaces: false,
      inputMode: true,
    }),
  ).toEqual({ mode: "icon", nameMaxWidth: null });
  // 360 phone: even without Fit the switch leaves no room for a name.
  expect(
    capsuleIdentity({
      width: 328,
      fontScale: 1,
      name: "Safari",
      fitAvailable: false,
      spaces: false,
      inputMode: true,
    }),
  ).toEqual({ mode: "icon", nameMaxWidth: null });
});
