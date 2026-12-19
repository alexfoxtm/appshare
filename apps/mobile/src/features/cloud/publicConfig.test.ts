/**
 * `resolveCloudPublicConfig` reads untrusted Expo `extra` values and decides
 * whether cloud sign-in and tracing are on. Each field either resolves to a
 * trimmed, secure value or to null; these tables pin that parsing without a
 * device or a real Expo runtime.
 */

import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

const harness = vi.hoisted(() => ({
  extra: undefined as unknown,
}));

vi.mock("expo-constants", () => ({
  default: {
    get expoConfig() {
      return { extra: harness.extra };
    },
  },
}));

import {
  CloudPublicConfigMissingError,
  hasCloudPublicConfig,
  hasTracingPublicConfig,
  resolveCloudPublicConfig,
  resolveRelayClerkTokenOptions,
} from "./publicConfig";

beforeEach(() => {
  harness.extra = undefined;
});

describe("resolveCloudPublicConfig", () => {
  it.each([
    ["a padded string", "  value  ", "value"],
    ["a string of only padding", " \t\n ", null],
    ["an empty string", "", null],
    ["a number", 42, null],
    ["an object", { value: "x" }, null],
    ["an array", ["x"], null],
    ["a boolean", true, null],
    ["null", null, null],
    ["undefined", undefined, null],
  ] as const)("trims %s or turns it into null", (_case, value, expected) => {
    const config = resolveCloudPublicConfig({
      clerk: { publishableKey: value, jwtTemplate: value },
      observability: { tracesDataset: value, tracesToken: value },
    });

    expect(config.clerk.publishableKey, "publishableKey").toBe(expected);
    expect(config.clerk.jwtTemplate, "jwtTemplate").toBe(expected);
    expect(config.observability.tracesDataset, "tracesDataset").toBe(expected);
    expect(config.observability.tracesToken, "tracesToken").toBe(expected);
  });

  it.each([
    ["a padded https URL", " https://traces.example/v1 ", "https://traces.example/v1"],
    [
      "an https URL with a port",
      "https://traces.example:8443/v1",
      "https://traces.example:8443/v1",
    ],
    ["an http URL", "http://traces.example/v1", null],
    ["a malformed URL", "not a url", null],
    ["an empty string", "", null],
    ["a whitespace-only string", "   ", null],
    ["a number", 42, null],
    ["an object", { url: "https://traces.example" }, null],
  ] as const)("resolves tracesUrl from %s", (_case, value, expected) => {
    const config = resolveCloudPublicConfig({ observability: { tracesUrl: value } });
    expect(config.observability.tracesUrl).toBe(expected);
  });

  it.each([
    ["a bare origin", "https://relay.example", "https://relay.example"],
    ["a trailing slash", "https://relay.example/", "https://relay.example"],
    ["padding", "  https://relay.example  ", "https://relay.example"],
    ["a path", "https://relay.example/x", null],
    ["an http URL", "http://relay.example", null],
    ["a query", "https://relay.example?x=1", null],
    ["credentials", "https://user:pass@relay.example", null],
    ["an empty string", "", null],
    ["a whitespace-only string", "   ", null],
    ["a number", 42, null],
    ["undefined", undefined, null],
  ] as const)("resolves relay.url from %s", (_case, value, expected) => {
    const config = resolveCloudPublicConfig({ relay: { url: value } });
    expect(config.relay.url).toBe(expected);
  });
});

const configured = {
  clerk: { publishableKey: "pk_test", jwtTemplate: "t3" },
  relay: { url: "https://relay.example" },
  observability: {
    tracesUrl: "https://traces.example/v1",
    tracesDataset: "dataset",
    tracesToken: "token",
  },
} as const;

describe("hasCloudPublicConfig", () => {
  it.each([
    ["key, template and relay are set", configured, true],
    ["the publishable key is missing", { ...configured, clerk: { jwtTemplate: "t3" } }, false],
    ["the JWT template is missing", { ...configured, clerk: { publishableKey: "pk_test" } }, false],
    ["the relay is missing", { ...configured, relay: {} }, false],
    [
      "the publishable key is blank",
      { ...configured, clerk: { ...configured.clerk, publishableKey: "  " } },
      false,
    ],
    ["the relay has a path", { ...configured, relay: { url: "https://relay.example/x" } }, false],
    ["the relay is not https", { ...configured, relay: { url: "http://relay.example" } }, false],
    ["there is no extra at all", undefined, false],
  ] as const)("is %s -> %s", (_case, extra, expected) => {
    harness.extra = extra;
    expect(hasCloudPublicConfig()).toBe(expected);
  });
});

describe("hasTracingPublicConfig", () => {
  it.each([
    ["URL, dataset and token are set", configured, true],
    [
      "the traces URL is missing",
      { ...configured, observability: { ...configured.observability, tracesUrl: undefined } },
      false,
    ],
    [
      "the dataset is missing",
      { ...configured, observability: { ...configured.observability, tracesDataset: undefined } },
      false,
    ],
    [
      "the token is missing",
      { ...configured, observability: { ...configured.observability, tracesToken: undefined } },
      false,
    ],
    [
      "the token is blank",
      { ...configured, observability: { ...configured.observability, tracesToken: "  " } },
      false,
    ],
    [
      "the traces URL is not https",
      {
        ...configured,
        observability: { ...configured.observability, tracesUrl: "http://traces.example/v1" },
      },
      false,
    ],
  ] as const)("is %s -> %s", (_case, extra, expected) => {
    expect(hasTracingPublicConfig(resolveCloudPublicConfig(extra))).toBe(expected);
  });
});

describe("resolveRelayClerkTokenOptions", () => {
  it.each([
    ["no clerk section", undefined],
    ["no JWT template", { clerk: { publishableKey: "pk_test" } }],
    ["a blank JWT template", { clerk: { jwtTemplate: "   " } }],
    ["a non-string JWT template", { clerk: { jwtTemplate: 42 } }],
  ] as const)("throws with %s", (_case, extra) => {
    harness.extra = extra;

    let thrown: unknown;
    try {
      resolveRelayClerkTokenOptions();
    } catch (error) {
      thrown = error;
    }

    expect(thrown).toBeInstanceOf(CloudPublicConfigMissingError);
    expect(thrown).toMatchObject({
      _tag: "CloudPublicConfigMissingError",
      key: "T3CODE_CLERK_JWT_TEMPLATE",
    });
    expect((thrown as CloudPublicConfigMissingError).message).toBe(
      "T3CODE_CLERK_JWT_TEMPLATE is not configured.",
    );
  });

  it("returns the trimmed template options when configured", () => {
    harness.extra = { clerk: { jwtTemplate: "  t3  " } };
    expect(resolveRelayClerkTokenOptions()).toEqual({ template: "t3", skipCache: true });
  });
});
