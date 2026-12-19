import type { EnvironmentConnectionPresentation } from "@t3tools/client-runtime/connection";
import { mFallback, msg, type M } from "gt-react-native";
import { describe, expect, it } from "vite-plus/test";

import { environmentStatusText, runtimeConnectionErrorText } from "./environmentStatusText";

const MARKED_UPDATE = msg`Update AppShare on your Mac.`;
const TRANSLATED_UPDATE = "Actualiza AppShare en tu Mac.";

/** Resolves the marked copy to a translation, so a raw English error would stand out. */
const translate: M = (message, values) => {
  const english = mFallback(message, values);
  return english === MARKED_UPDATE ? TRANSLATED_UPDATE : english;
};

const environmentCases: ReadonlyArray<{
  readonly name: string;
  readonly connection: EnvironmentConnectionPresentation;
  readonly expected: string;
  readonly resolve?: M;
}> = [
  {
    name: "unsupported shows its error instead of the generic copy",
    connection: {
      phase: "unsupported",
      error: "Update AppShare on your Mac.",
      traceId: null,
    },
    expected: "Update AppShare on your Mac.",
  },
  {
    name: "unsupported without an error falls back to the generic copy",
    connection: { phase: "unsupported", error: null, traceId: null },
    expected: "Client not supported",
  },
  {
    name: "error names its reason",
    connection: { phase: "error", error: "Boom", traceId: null },
    expected: "Connection failed. Reason: Boom",
  },
  {
    name: "reconnecting keeps the reason",
    connection: { phase: "reconnecting", error: "Boom", traceId: null },
    expected: "Failed to connect. Reconnecting... Reason: Boom",
  },
  {
    name: "an approval wait shows the approval text, not a failure",
    connection: {
      phase: "reconnecting",
      error: "Boom",
      awaitingApproval: true,
      traceId: null,
    },
    expected: "Boom",
  },
  {
    name: "available",
    connection: { phase: "available", error: null, traceId: null },
    expected: "Available",
  },
  {
    name: "offline",
    connection: { phase: "offline", error: null, traceId: null },
    expected: "Offline",
  },
  {
    name: "connecting",
    connection: { phase: "connecting", error: null, traceId: null },
    expected: "Connecting...",
  },
  {
    name: "connected",
    connection: { phase: "connected", error: null, traceId: null },
    expected: "Connected",
  },
  {
    name: "a marked error resolves, never the raw English error",
    connection: {
      phase: "error",
      error: "Boom raw English",
      i18nError: [MARKED_UPDATE],
      traceId: null,
    },
    expected: `Connection failed. Reason: ${TRANSLATED_UPDATE}`,
    resolve: translate,
  },
];

const runtimeCases: ReadonlyArray<{
  readonly name: string;
  readonly state: Parameters<typeof runtimeConnectionErrorText>[0];
  readonly expected: string | null;
  readonly resolve?: M;
}> = [
  { name: "no error", state: { connectionError: null }, expected: null },
  { name: "a plain error", state: { connectionError: "Boom" }, expected: "Boom" },
  {
    name: "a marked error resolves",
    state: { connectionError: "Boom raw English", i18nConnectionError: [MARKED_UPDATE] },
    expected: TRANSLATED_UPDATE,
    resolve: translate,
  },
];

describe("environmentStatusText", () => {
  it.each(environmentCases)("$name", ({ connection, expected, resolve }) => {
    expect(
      resolve === undefined
        ? environmentStatusText(connection)
        : environmentStatusText(connection, resolve),
    ).toBe(expected);
  });
});

describe("runtimeConnectionErrorText", () => {
  it.each(runtimeCases)("$name", ({ state, expected, resolve }) => {
    expect(
      resolve === undefined
        ? runtimeConnectionErrorText(state)
        : runtimeConnectionErrorText(state, resolve),
    ).toBe(expected);
  });
});
