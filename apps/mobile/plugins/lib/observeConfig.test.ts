import { expect, it } from "vite-plus/test";

import { hasValidProjectId, isObserveConfigured } from "./observeConfig.cjs";

const PROJECT_ID = "d763fcb8-d37c-41ea-a773-b54a0ab4a454";
const RELAY = "https://relay.example.test";

it.each([
  ["relay and project ID", { relay: { url: RELAY }, eas: { projectId: PROJECT_ID } }, true],
  [
    "relay and uppercase project ID",
    { relay: { url: RELAY }, eas: { projectId: PROJECT_ID.toUpperCase() } },
    true,
  ],
  // The manifest has no extra.eas.projectId today: a relay alone must not advertise reporting.
  ["relay only", { relay: { url: RELAY } }, false],
  ["relay and invalid project ID", { relay: { url: RELAY }, eas: { projectId: "invalid" } }, false],
  ["relay and empty project ID", { relay: { url: RELAY }, eas: { projectId: "" } }, false],
  ["blank relay and project ID", { relay: { url: "  " }, eas: { projectId: PROJECT_ID } }, false],
  ["project ID only", { eas: { projectId: PROJECT_ID } }, false],
  ["no extra", {}, false],
  ["missing extra", undefined, false],
])("isObserveConfigured with %s is %s", (_name, extra, configured) => {
  expect(isObserveConfigured(extra)).toBe(configured);
});

it("accepts only an EAS project ID", () => {
  expect(hasValidProjectId(PROJECT_ID)).toBe(true);
  expect(hasValidProjectId(PROJECT_ID.toUpperCase())).toBe(true);
  expect(hasValidProjectId("d763fcb8-d37c-41ea-a773-b54a0ab4a45")).toBe(false);
  expect(hasValidProjectId("not-a-uuid")).toBe(false);
  expect(hasValidProjectId(42)).toBe(false);
});
