import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

const harness = vi.hoisted(() => ({
  version: undefined as string | undefined,
  sessionId: "session-default",
  appVariant: undefined as unknown,
  resolveCloudPublicConfig: vi.fn(),
  hasTracingPublicConfig: vi.fn(),
  connectionTracesEnabled: vi.fn(() => true),
  layer: vi.fn(),
}));

vi.mock("expo-constants", () => ({
  default: {
    get expoConfig() {
      return { version: harness.version, extra: { appVariant: harness.appVariant } };
    },
    get sessionId() {
      return harness.sessionId;
    },
  },
}));

vi.mock("../cloud/publicConfig", () => ({
  resolveCloudPublicConfig: harness.resolveCloudPublicConfig,
  hasTracingPublicConfig: harness.hasTracingPublicConfig,
}));

vi.mock("@t3tools/shared/relayTracing", () => ({ layer: harness.layer }));

vi.mock("./diagnosticsSetting", () => ({
  connectionTracesEnabled: harness.connectionTracesEnabled,
}));

import { layerFromConfig, resolveTracingConfig, type TracingResource } from "./tracing";

const resource = (overrides: Partial<TracingResource> = {}): TracingResource => ({
  serviceVersion: "1.2.3",
  serviceInstanceId: "session-1",
  appVariant: "preview",
  ...overrides,
});

const lastLayerCall = () => {
  const call = harness.layer.mock.calls.at(-1);
  if (!call) throw new Error("RelayTracing.layer was not called");
  return call;
};

beforeEach(() => {
  harness.version = undefined;
  harness.sessionId = "session-default";
  harness.appVariant = undefined;
  harness.resolveCloudPublicConfig.mockReturnValue(null);
  harness.hasTracingPublicConfig.mockReturnValue(false);
  harness.connectionTracesEnabled.mockClear();
  harness.layer.mockClear();
  vi.stubGlobal("__DEV__", false);
});

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("resolveTracingConfig", () => {
  it.each([
    ["a null public config", null],
    [
      "a public config without a tracing section",
      {
        clerk: { publishableKey: "pk", jwtTemplate: "template" },
        relay: { url: "https://relay.example" },
        observability: { tracesUrl: null, tracesDataset: null, tracesToken: null },
      },
    ],
  ] as const)("returns null for %s", (_case, config) => {
    harness.resolveCloudPublicConfig.mockReturnValue(config);
    harness.hasTracingPublicConfig.mockReturnValue(false);

    expect(resolveTracingConfig()).toBeNull();
    expect(harness.hasTracingPublicConfig).toHaveBeenCalledWith(config);
  });

  it("keeps exactly the tracing fields and drops other observability fields", () => {
    harness.resolveCloudPublicConfig.mockReturnValue({
      clerk: { publishableKey: "pk", jwtTemplate: "template" },
      relay: { url: "https://relay.example" },
      observability: {
        tracesUrl: "https://traces.example/v1",
        tracesDataset: "dataset",
        tracesToken: "token",
        crashReportsDsn: "https://crash.example",
      },
    });
    harness.hasTracingPublicConfig.mockReturnValue(true);

    expect(resolveTracingConfig()).toEqual({
      tracesUrl: "https://traces.example/v1",
      tracesDataset: "dataset",
      tracesToken: "token",
    });
  });
});

describe("layerFromConfig release channel", () => {
  it.each([
    ["__DEV__ with a production variant", true, "production", "dev"],
    ["a development variant", false, "development", "dev"],
    ["a preview variant", false, "preview", "preview"],
    ["a production variant", false, "production", "stable"],
    ["an unknown variant", false, "staging", undefined],
    ["an empty variant", false, "", undefined],
  ] as const)("maps %s", (_case, dev, variant, channel) => {
    vi.stubGlobal("__DEV__", dev);

    layerFromConfig(null, resource({ appVariant: variant }));

    const attributes = lastLayerCall()[1].attributes;
    if (channel === undefined) {
      expect(attributes).toBeUndefined();
    } else {
      expect(attributes?.["t3code.release.channel"]).toBe(channel);
    }
  });
});

describe("layerFromConfig relay resource", () => {
  it("passes the mobile resource and the enabled predicate as a function", () => {
    const config = { tracesUrl: "https://traces.example/v1", tracesDataset: "d", tracesToken: "t" };

    layerFromConfig(config, resource());

    expect(harness.layer).toHaveBeenCalledWith(
      config,
      {
        serviceName: "t3code-mobile",
        serviceVersion: "1.2.3",
        runtime: "react-native",
        serviceInstanceId: "session-1",
        client: "mobile-preview",
        attributes: expect.objectContaining({ "t3code.release.channel": "preview" }),
      },
      { isEnabled: harness.connectionTracesEnabled },
    );

    const options = harness.layer.mock.calls[0]![2];
    expect(typeof options.isEnabled).toBe("function");
    expect(options.isEnabled).toBe(harness.connectionTracesEnabled);
  });

  it("still builds the layer with a null config", () => {
    layerFromConfig(null, resource({ appVariant: "development" }));

    expect(harness.layer).toHaveBeenCalledWith(
      null,
      expect.objectContaining({
        serviceVersion: "1.2.3",
        serviceInstanceId: "session-1",
        client: "mobile-development",
      }),
      { isEnabled: harness.connectionTracesEnabled },
    );
  });
});

describe("the module-level layer", () => {
  it.each([
    ["a string variant", "preview", "preview"],
    ["a non-string variant", 42, "unknown"],
    ["a missing variant", undefined, "unknown"],
  ] as const)("reads the Expo constants for %s", async (_case, variant, expectedVariant) => {
    harness.version = "9.9.9";
    harness.sessionId = "session-6";
    harness.appVariant = variant;
    harness.layer.mockClear();
    vi.resetModules();

    await import("./tracing");

    expect(harness.layer).toHaveBeenCalledWith(
      null,
      expect.objectContaining({
        serviceVersion: "9.9.9",
        serviceInstanceId: "session-6",
        client: `mobile-${expectedVariant}`,
      }),
      { isEnabled: harness.connectionTracesEnabled },
    );
  });
});
