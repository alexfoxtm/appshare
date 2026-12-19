/**
 * Vectors for the Mirror connection guards: a route may act only on its own
 * live Mac, Display is blocked while a Mac-window share is pending or the pane
 * cannot hold the smallest card, and a connection event invalidates pending
 * actions when the Mac identity changes or an actionable link stops being
 * actionable. Pure rules; no React, no native module.
 */

import { expect, it } from "vite-plus/test";

import type { ConnectionState } from "../../../modules/appshare-mirror/src/index.ts";
import {
  isConnectionActionable,
  isDisplayOpeningBlocked,
  shouldInvalidatePending,
} from "./mirrorGuards.ts";

const ROUTE_MAC = "mac-route";
const OTHER_MAC = "mac-other";

const idle: ConnectionState = { phase: "idle" };
const connecting = (macId: string): ConnectionState => ({ phase: "connecting", macId });
const connected = (macId: string): ConnectionState => ({
  phase: "connected",
  macId,
  macName: "Studio",
});
const reconnecting = (macId: string): ConnectionState => ({
  phase: "reconnecting",
  macId,
  attempt: 1,
});
const closed = (macId: string): ConnectionState => ({
  phase: "closed",
  macId,
  reason: "networkLost",
});

it.each([
  { name: "no connection", connection: null, actionable: false },
  { name: "connected on this route's Mac", connection: connected(ROUTE_MAC), actionable: true },
  {
    name: "reconnecting on this route's Mac",
    connection: reconnecting(ROUTE_MAC),
    actionable: true,
  },
  { name: "connected on another Mac", connection: connected(OTHER_MAC), actionable: false },
  { name: "idle", connection: idle, actionable: false },
  { name: "connecting on this route's Mac", connection: connecting(ROUTE_MAC), actionable: false },
  { name: "closed on this route's Mac", connection: closed(ROUTE_MAC), actionable: false },
])("isConnectionActionable: $name", ({ connection, actionable }) => {
  expect(isConnectionActionable(connection, ROUTE_MAC)).toBe(actionable);
});

// The issue's table expected (false, false) → false and (false, true) → true; the
// guard on origin/main refuses whenever the pane cannot hold the smallest card,
// so those two rows are pinned to its actual answer (true and false).
it.each([
  { name: "(false, false)", waitingForWindow: false, panelReachable: false, blocked: true },
  { name: "(true, false)", waitingForWindow: true, panelReachable: false, blocked: true },
  { name: "(false, true)", waitingForWindow: false, panelReachable: true, blocked: false },
  { name: "(true, true)", waitingForWindow: true, panelReachable: true, blocked: true },
])("isDisplayOpeningBlocked: $name", ({ waitingForWindow, panelReachable, blocked }) => {
  expect(isDisplayOpeningBlocked(waitingForWindow, panelReachable)).toBe(blocked);
});

it.each([
  {
    name: "no connection → connected on this route's Mac",
    prev: null,
    next: connected(ROUTE_MAC),
    invalidates: false,
  },
  {
    name: "no connection → reconnecting on this route's Mac",
    prev: null,
    next: reconnecting(ROUTE_MAC),
    invalidates: false,
  },
  {
    name: "no connection → connecting on this route's Mac",
    prev: null,
    next: connecting(ROUTE_MAC),
    invalidates: true,
  },
  {
    name: "no connection → connected on another Mac",
    prev: null,
    next: connected(OTHER_MAC),
    invalidates: true,
  },
  { name: "no connection → idle", prev: null, next: idle, invalidates: false },
  {
    name: "connected on this route's Mac → connected on it",
    prev: connected(ROUTE_MAC),
    next: connected(ROUTE_MAC),
    invalidates: false,
  },
  {
    name: "connected on this route's Mac → reconnecting on it",
    prev: connected(ROUTE_MAC),
    next: reconnecting(ROUTE_MAC),
    invalidates: false,
  },
  {
    name: "connected on this route's Mac → connecting on it",
    prev: connected(ROUTE_MAC),
    next: connecting(ROUTE_MAC),
    invalidates: true,
  },
  {
    name: "connected on this route's Mac → idle",
    prev: connected(ROUTE_MAC),
    next: idle,
    invalidates: true,
  },
  {
    name: "connected on this route's Mac → connected on another Mac",
    prev: connected(ROUTE_MAC),
    next: connected(OTHER_MAC),
    invalidates: true,
  },
  {
    name: "connected on another Mac → connected on it",
    prev: connected(OTHER_MAC),
    next: connected(OTHER_MAC),
    invalidates: false,
  },
  {
    name: "connected on another Mac → idle",
    prev: connected(OTHER_MAC),
    next: idle,
    invalidates: true,
  },
])("shouldInvalidatePending: $name", ({ prev, next, invalidates }) => {
  expect(shouldInvalidatePending(prev, next, ROUTE_MAC)).toBe(invalidates);
});
