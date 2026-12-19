import { afterAll, beforeEach, expect, it, vi } from "vite-plus/test";

import { tryOpenExternalUrl, tryOpenWebLink } from "./openExternalUrl";

const mocks = vi.hoisted(() => ({
  openURL: vi.fn(),
}));

vi.mock("react-native", () => ({ Linking: { openURL: mocks.openURL } }));

const consoleError = vi.spyOn(console, "error");

beforeEach(() => {
  mocks.openURL.mockReset();
  mocks.openURL.mockResolvedValue(undefined);
  consoleError.mockReset();
  consoleError.mockImplementation(() => {});
});

afterAll(() => {
  consoleError.mockRestore();
});

const webLinkRows = [
  {
    openURL: "resolves",
    url: "https://example.com/a?b=1",
    expected: true,
  },
  {
    openURL: "resolves",
    url: "http://example.com",
    expected: true,
  },
  {
    openURL: "resolves",
    url: "HTTPS://Example.com",
    expected: true,
  },
  {
    openURL: "resolves",
    url: "mailto:someone@example.com",
    expected: true,
  },
  {
    openURL: "resolves",
    url: "tel:+15551234",
    expected: true,
  },
  {
    openURL: "any",
    url: "file:///etc/passwd",
    expected: false,
  },
  {
    openURL: "any",
    url: "javascript:alert(1)",
    expected: false,
  },
  {
    openURL: "any",
    url: "appshare://pair?x=1",
    expected: false,
  },
  {
    openURL: "any",
    url: "ftp://example.com",
    expected: false,
  },
  {
    openURL: "any",
    url: "not a url",
    expected: false,
  },
  {
    openURL: "any",
    url: "",
    expected: false,
  },
] as const;

it.each(webLinkRows)(
  "tryOpenWebLink($url) returns $expected when openURL $openURL",
  async ({ openURL, url, expected }) => {
    if (openURL === "resolves") {
      mocks.openURL.mockResolvedValue(undefined);
    }
    await expect(tryOpenWebLink(url)).resolves.toBe(expected);
    if (expected) {
      expect(mocks.openURL).toHaveBeenCalledOnce();
      expect(mocks.openURL).toHaveBeenCalledWith(url);
    } else {
      expect(mocks.openURL).not.toHaveBeenCalled();
    }
    expect(consoleError).not.toHaveBeenCalled();
  },
);

const externalUrlRows = [
  {
    openURL: "resolves",
    url: "appshare://pair?x=1",
    target: undefined,
    expected: true,
  },
  {
    openURL: "rejects",
    url: "https://example.com",
    target: undefined,
    expected: false,
    error: { message: "Failed to open external-link URL with the https scheme.", match: "exact" },
  },
  {
    openURL: "rejects",
    url: "custom:thing",
    target: undefined,
    expected: false,
    error: { message: "Failed to open external-link URL with the custom scheme.", match: "exact" },
  },
  {
    openURL: "rejects",
    url: "https://example.com",
    target: "provider-auth",
    expected: false,
    error: { message: "Failed to open provider-auth URL", match: "startsWith" },
  },
  {
    openURL: "rejects",
    url: "not a url",
    target: undefined,
    expected: false,
    error: { message: "Failed to open external-link URL with the unknown scheme.", match: "exact" },
  },
] as const;

it.each(externalUrlRows)(
  "tryOpenExternalUrl($url, $target) returns $expected when openURL $openURL",
  async ({ openURL, url, target, expected, error }) => {
    if (openURL === "rejects") {
      mocks.openURL.mockRejectedValue(new Error("no handler"));
    }
    const open = target === undefined ? tryOpenExternalUrl(url) : tryOpenExternalUrl(url, target);
    await expect(open).resolves.toBe(expected);
    expect(mocks.openURL).toHaveBeenCalledOnce();
    expect(mocks.openURL).toHaveBeenCalledWith(url);
    if (expected) {
      expect(consoleError).not.toHaveBeenCalled();
      return;
    }
    expect(consoleError).toHaveBeenCalledOnce();
    const message: unknown = consoleError.mock.calls[0]?.[0];
    expect(typeof message).toBe("string");
    if (error?.match === "startsWith") {
      expect(String(message).startsWith(error.message)).toBe(true);
    } else {
      expect(message).toBe(error?.message);
    }
  },
);
