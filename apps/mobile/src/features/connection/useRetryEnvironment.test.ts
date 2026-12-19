/**
 * The retry-versus-enable choice: a switched-off environment is turned back on
 * instead of retried, an enabled or unknown one retries, the decision is read
 * from the catalog on every call, and the commands keep the labels the UI shows.
 */

import type { EnvironmentId } from "@t3tools/contracts";
import { beforeEach, expect, it, vi } from "vite-plus/test";

type CatalogEntry = { enabled: boolean };
type Catalog = { isReady: boolean; entries: Map<string, CatalogEntry> };

const harness = vi.hoisted(() => ({
  catalog: { isReady: true, entries: new Map() } as Catalog,
  retryNow: vi.fn(),
  setEnabled: vi.fn(),
  commandLabels: [] as string[],
}));

vi.mock("@effect/atom-react", () => ({
  useAtomValue: () => harness.catalog,
}));

vi.mock("../../connection/catalog", () => ({
  environmentCatalog: {
    catalogValueAtom: "environment-catalog-value",
    retryNow: { label: "environment-catalog:retry-now" },
    setEnabled: { label: "environment-catalog:set-enabled" },
  },
}));

vi.mock("../../state/use-atom-command", () => ({
  useAtomCommand: (command: { readonly label: string }, options?: string | { label?: string }) => {
    harness.commandLabels.push(
      typeof options === "string" ? options : (options?.label ?? command.label),
    );
    return command.label === "environment-catalog:retry-now"
      ? harness.retryNow
      : harness.setEnabled;
  },
}));

import { useRetryEnvironment } from "./useRetryEnvironment";

const environmentId = "env-1" as EnvironmentId;

function catalog(entries: Record<string, CatalogEntry>): Catalog {
  return { isReady: true, entries: new Map(Object.entries(entries)) };
}

function renderRetry() {
  harness.commandLabels.length = 0;
  return useRetryEnvironment();
}

beforeEach(() => {
  harness.retryNow.mockReset();
  harness.setEnabled.mockReset();
  harness.catalog = catalog({});
});

it("enables a switched-off environment instead of retrying it", () => {
  harness.catalog = catalog({ "env-1": { enabled: false } });
  const retry = renderRetry();

  retry(environmentId);

  expect(harness.setEnabled.mock.calls).toEqual([[{ environmentId, enabled: true }]]);
  expect(harness.retryNow).not.toHaveBeenCalled();
});

it("retries an enabled environment", () => {
  harness.catalog = catalog({ "env-1": { enabled: true } });
  const retry = renderRetry();

  retry(environmentId);

  expect(harness.retryNow.mock.calls).toEqual([[environmentId]]);
  expect(harness.setEnabled).not.toHaveBeenCalled();
});

it("retries an environment missing from the catalog", () => {
  const retry = renderRetry();

  retry(environmentId);

  expect(harness.retryNow.mock.calls).toEqual([[environmentId]]);
  expect(harness.setEnabled).not.toHaveBeenCalled();
});

it("reads the catalog choice on every call, not once at hook render", () => {
  harness.catalog = catalog({ "env-1": { enabled: false } });
  const retry = renderRetry();

  retry(environmentId);
  expect(harness.setEnabled).toHaveBeenCalledTimes(1);
  expect(harness.retryNow).not.toHaveBeenCalled();

  // The same callback sees the entry change under it.
  harness.catalog.entries.set("env-1", { enabled: true });
  retry(environmentId);
  expect(harness.retryNow.mock.calls).toEqual([[environmentId]]);

  // A later render reads the new catalog value too.
  harness.catalog = catalog({ "env-1": { enabled: false } });
  renderRetry()(environmentId);
  expect(harness.setEnabled).toHaveBeenCalledTimes(2);
});

it("creates the commands with the labels the UI reports", () => {
  renderRetry();

  expect(harness.commandLabels).toEqual(["environment retry", "environment toggle"]);
});
