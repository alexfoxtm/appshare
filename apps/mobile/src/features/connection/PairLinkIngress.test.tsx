import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, beforeEach, expect, it, vi } from "vite-plus/test";

import { PairLinkIngress } from "./PairLinkIngress";

const pairingUrl = "https://mac.example.test/pair#token=ABC123";
const pairLink = `appshare://pair?pairingUrl=${encodeURIComponent(pairingUrl)}`;

const harness = vi.hoisted(() => ({
  initialUrl: null as string | null,
  listeners: [] as Array<(event: { url?: string }) => void>,
  removed: 0,
  alert: vi.fn(),
  confirm: vi.fn(),
  registered: [] as Array<{ pairingUrl: string }>,
  outcome: "success" as "success" | "failure",
  failureMessage: "The Mac refused the pairing.",
}));

vi.mock("react-native", () => ({
  Linking: {
    getInitialURL: () => Promise.resolve(harness.initialUrl),
    addEventListener: (_event: string, listener: (event: { url?: string }) => void) => {
      harness.listeners.push(listener);
      return {
        remove: () => {
          harness.removed += 1;
          const index = harness.listeners.indexOf(listener);
          if (index >= 0) harness.listeners.splice(index, 1);
        },
      };
    },
  },
}));

vi.mock("../../components/ui/Dialog", () => ({
  alert: harness.alert,
  confirm: harness.confirm,
}));

vi.mock("../../connection/onboarding", async () => {
  const Effect = await import("effect/Effect");
  return {
    registerPairing: {
      label: "mobile:test:register-pairing",
      run: (_registry: unknown, input: { pairingUrl: string }) => {
        harness.registered.push(input);
        return harness.outcome === "success"
          ? Effect.succeed({ status: "saved", macId: "0123456789ABCDEF" })
          : Effect.fail({ _tag: "PairingRefused", message: harness.failureMessage });
      },
    },
  };
});

let now = 1_000;

beforeEach(() => {
  now = 1_000;
  vi.spyOn(Date, "now").mockImplementation(() => now);
});

afterEach(() => {
  vi.restoreAllMocks();
  harness.initialUrl = null;
  harness.listeners.length = 0;
  harness.removed = 0;
  harness.alert.mockReset();
  harness.confirm.mockReset();
  harness.registered.length = 0;
  harness.outcome = "success";
  harness.failureMessage = "The Mac refused the pairing.";
});

function render() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const root = createRoot(document.createElement("div"));
  act(() => root.render(<PairLinkIngress />));
  return {
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

// The launch URL arrives through a promise: let its `.then` run inside act.
const flush = () =>
  act(async () => {
    await Promise.resolve();
  });

const deliver = (url: string) =>
  act(async () => {
    for (const listener of harness.listeners.slice()) listener({ url });
  });

const confirmLast = async () => {
  const request = harness.confirm.mock.calls.at(-1)![0] as { onConfirm: () => void };
  await act(async () => {
    request.onConfirm();
  });
  await flush();
};

it("registers a repeated pair link once within 2 s and again after", async () => {
  harness.initialUrl = pairLink;
  using _ingress = render();
  await flush();
  expect(harness.confirm).toHaveBeenCalledOnce();
  await confirmLast();
  expect(harness.registered).toEqual([{ pairingUrl }]);

  // iOS reports the same launch URL again through the first event.
  now += 1_999;
  await deliver(pairLink);
  expect(harness.confirm).toHaveBeenCalledOnce();
  expect(harness.registered).toHaveLength(1);

  now += 2;
  await deliver(pairLink);
  expect(harness.confirm).toHaveBeenCalledTimes(2);
  await confirmLast();
  expect(harness.registered).toHaveLength(2);
});

it("says an unreadable pair link is invalid and never registers it", async () => {
  harness.initialUrl = "appshare://pair";
  using _ingress = render();
  await flush();
  expect(harness.alert).toHaveBeenCalledWith(
    "That pairing link isn't valid",
    "The link is missing its pairing address. Ask for a new link, or add the Mac from Add Mac.",
  );
  expect(harness.confirm).not.toHaveBeenCalled();
  expect(harness.registered).toEqual([]);
});

it("ignores a non-pair link", async () => {
  harness.initialUrl = `appshare://threads?pairingUrl=${encodeURIComponent(pairingUrl)}`;
  using _ingress = render();
  await flush();
  expect(harness.alert).not.toHaveBeenCalled();
  expect(harness.confirm).not.toHaveBeenCalled();
  expect(harness.registered).toEqual([]);
});

it("says Paired after a saved pairing", async () => {
  harness.initialUrl = pairLink;
  using _ingress = render();
  await flush();
  await confirmLast();
  expect(harness.alert).toHaveBeenCalledWith("Paired", "The Mac is in your saved Macs.");
});

it("says Couldn't pair with the cause after a failed pairing", async () => {
  harness.outcome = "failure";
  harness.initialUrl = pairLink;
  using _ingress = render();
  await flush();
  await confirmLast();
  expect(harness.alert).toHaveBeenCalledWith("Couldn't pair", "The Mac refused the pairing.");
});
