import type { EnvironmentId, RelayClientEnvironmentRecord } from "@t3tools/contracts/relay";
import { describe, expect, it } from "vite-plus/test";

import type { ConnectedEnvironmentSummary } from "../../state/remote-runtime-types";
import { relayManagedEnvironmentIds, splitEnvironmentSections } from "./environmentSections";

function summary(id: string, isRelayManaged: boolean): ConnectedEnvironmentSummary {
  return {
    environmentId: id as EnvironmentId,
    environmentLabel: id,
    displayUrl: "https://mac.example",
    isRelayManaged,
    isEnabled: true,
    isPinned: false,
    connectionState: "connected",
    connectionError: null,
    connectionErrorTraceId: null,
  };
}

function cloud(id: string): RelayClientEnvironmentRecord {
  return { environmentId: id as EnvironmentId } as RelayClientEnvironmentRecord;
}

const relayManagedCases: ReadonlyArray<{
  readonly name: string;
  readonly environments: ReadonlyArray<ConnectedEnvironmentSummary>;
  readonly expected: ReadonlyArray<string>;
}> = [
  { name: "no environments", environments: [], expected: [] },
  {
    name: "keeps only relay-managed environments",
    environments: [summary("a", true), summary("b", false)],
    expected: ["a"],
  },
  {
    name: "keeps every relay-managed environment",
    environments: [summary("a", true), summary("b", false), summary("c", true)],
    expected: ["a", "c"],
  },
  {
    name: "dedupes a repeated relay-managed environment",
    environments: [summary("a", true), summary("a", true)],
    expected: ["a"],
  },
];

const splitCases: ReadonlyArray<{
  readonly name: string;
  readonly connectedEnvironments: ReadonlyArray<ConnectedEnvironmentSummary>;
  readonly cloudEnvironments: ReadonlyArray<RelayClientEnvironmentRecord> | null;
  readonly expected: {
    readonly local: ReadonlyArray<string>;
    readonly connectedCloud: ReadonlyArray<string>;
    readonly availableCloud: ReadonlyArray<string>;
  };
}> = [
  {
    name: "no environments and no cloud list",
    connectedEnvironments: [],
    cloudEnvironments: null,
    expected: { local: [], connectedCloud: [], availableCloud: [] },
  },
  {
    name: "no saved environments offers every cloud environment",
    connectedEnvironments: [],
    cloudEnvironments: [cloud("d"), cloud("e")],
    expected: { local: [], connectedCloud: [], availableCloud: ["d", "e"] },
  },
  {
    name: "a non-relay environment is local",
    connectedEnvironments: [summary("a", false)],
    cloudEnvironments: null,
    expected: { local: ["a"], connectedCloud: [], availableCloud: [] },
  },
  {
    name: "a saved relay environment is not offered again",
    connectedEnvironments: [summary("a", false), summary("b", true)],
    cloudEnvironments: [cloud("b"), cloud("c")],
    expected: { local: ["a"], connectedCloud: ["b"], availableCloud: ["c"] },
  },
  {
    name: "preserves cloud order in the available list",
    connectedEnvironments: [summary("a", false), summary("b", true), summary("c", true)],
    cloudEnvironments: [cloud("c"), cloud("d"), cloud("b")],
    expected: { local: ["a"], connectedCloud: ["b", "c"], availableCloud: ["d"] },
  },
  {
    name: "preserves input order inside each section",
    connectedEnvironments: [summary("b", true), summary("a", false)],
    cloudEnvironments: [cloud("b")],
    expected: { local: ["a"], connectedCloud: ["b"], availableCloud: [] },
  },
];

describe("relayManagedEnvironmentIds", () => {
  it.each(relayManagedCases)("$name", ({ environments, expected }) => {
    expect(relayManagedEnvironmentIds(environments)).toEqual(new Set(expected));
  });
});

describe("splitEnvironmentSections", () => {
  it.each(splitCases)("$name", ({ connectedEnvironments, cloudEnvironments, expected }) => {
    const sections = splitEnvironmentSections({ connectedEnvironments, cloudEnvironments });

    expect({
      local: sections.localEnvironments.map((environment) => environment.environmentId),
      connectedCloud: sections.connectedCloudEnvironments.map(
        (environment) => environment.environmentId,
      ),
      availableCloud: sections.availableCloudEnvironments.map(
        (environment) => environment.environmentId,
      ),
    }).toEqual(expected);
  });
});
