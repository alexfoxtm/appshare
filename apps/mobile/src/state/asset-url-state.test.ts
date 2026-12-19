/**
 * The asset URL state decisions: an offline, reconnecting, errored or
 * unsupported connection always reads as disconnected, even over a Success; a
 * connected failure keeps the shared reason while an idle one does not.
 */

import type { EnvironmentConnectionPhase } from "@t3tools/client-runtime/connection";
import type { AssetUrlState as SharedAssetUrlState } from "@t3tools/client-runtime/state/assets";
import { describe, expect, it } from "vite-plus/test";

import { deriveAssetUrlState, type AssetUrlState } from "./asset-url-state";

const S = {
  _tag: "Success",
  url: "https://mac.example/a.png",
  expiresAt: 1,
} as const satisfies SharedAssetUrlState;
const L = { _tag: "Loading" } as const satisfies SharedAssetUrlState;
const F = { _tag: "Failure" } as const satisfies SharedAssetUrlState;
const FM = {
  _tag: "Failure",
  reason: "missing-file-access",
} as const satisfies SharedAssetUrlState;

const loading: AssetUrlState = { _tag: "Loading" };
const disconnected: AssetUrlState = { _tag: "Failure", reason: "disconnected" };
const failed: AssetUrlState = { _tag: "Failure", reason: "failed" };
const missingFileAccess: AssetUrlState = { _tag: "Failure", reason: "missing-file-access" };

describe("deriveAssetUrlState", () => {
  type Case = {
    readonly name: string;
    readonly connectionPhase: EnvironmentConnectionPhase;
    readonly shared: SharedAssetUrlState;
    readonly expected: AssetUrlState;
  };

  it.each<Case>([
    {
      name: "offline reads a ready URL as disconnected",
      connectionPhase: "offline",
      shared: S,
      expected: disconnected,
    },
    {
      name: "reconnecting reads a missing-file failure as disconnected",
      connectionPhase: "reconnecting",
      shared: FM,
      expected: disconnected,
    },
    {
      name: "error reads loading as disconnected",
      connectionPhase: "error",
      shared: L,
      expected: disconnected,
    },
    {
      name: "unsupported reads a ready URL as disconnected",
      connectionPhase: "unsupported",
      shared: S,
      expected: disconnected,
    },
    {
      name: "available passes a ready URL through",
      connectionPhase: "available",
      shared: S,
      expected: S,
    },
    {
      name: "available keeps loading",
      connectionPhase: "available",
      shared: L,
      expected: loading,
    },
    {
      name: "available reads a plain failure as disconnected",
      connectionPhase: "available",
      shared: F,
      expected: disconnected,
    },
    {
      name: "available reads a missing-file failure as disconnected",
      connectionPhase: "available",
      shared: FM,
      expected: disconnected,
    },
    {
      name: "connecting keeps loading over a plain failure",
      connectionPhase: "connecting",
      shared: F,
      expected: loading,
    },
    {
      name: "connected passes a ready URL through",
      connectionPhase: "connected",
      shared: S,
      expected: S,
    },
    {
      name: "connected keeps loading",
      connectionPhase: "connected",
      shared: L,
      expected: loading,
    },
    {
      name: "connected keeps the shared missing-file reason",
      connectionPhase: "connected",
      shared: FM,
      expected: missingFileAccess,
    },
    {
      name: "connected falls back to failed for a reasonless failure",
      connectionPhase: "connected",
      shared: F,
      expected: failed,
    },
  ])("$name", ({ connectionPhase, shared, expected }) => {
    expect(deriveAssetUrlState({ connectionPhase, shared })).toEqual(expected);
  });
});
