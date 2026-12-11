import { act } from "react";
import type { ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { PairEnvironmentSheet } from "./PairEnvironmentSheet";

const harness = vi.hoisted(() => ({
  available: false,
  anchorTag: null as unknown,
  scanCalls: [] as Array<{ anchorTag: number; copy?: Record<string, string> }>,
  result: undefined as unknown,
  pending: undefined as Promise<unknown> | undefined,
  sheetDismissDisabled: [] as Array<boolean | undefined>,
}));

vi.mock("expo", async () => {
  const React = await import("react");
  return {
    requireOptionalNativeModule: () => ({}),
    requireNativeView: () =>
      React.forwardRef(function FakeAnchor(
        props: { readonly onLayout?: () => void },
        ref: unknown,
      ) {
        React.useImperativeHandle(ref as never, () => ({ fakeAnchor: true }));
        React.useEffect(() => {
          props.onLayout?.();
        }, [props.onLayout]);
        return null;
      }),
  };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: { OS: "ios" },
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    findNodeHandle: () => harness.anchorTag,
  };
});

vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});

vi.mock("../../components/ui/Button", async () => {
  const React = await import("react");
  return {
    Button: (props: {
      readonly label: string;
      readonly disabled?: boolean;
      readonly onPress: () => void;
    }) =>
      React.createElement(
        "button",
        { disabled: props.disabled, onClick: props.onPress },
        props.label,
      ),
  };
});

vi.mock("../../components/ui/Sheet", async () => {
  const React = await import("react");
  return {
    Sheet: (props: { readonly children?: ReactNode; readonly dismissDisabled?: boolean }) => {
      harness.sheetDismissDisabled.push(props.dismissDisabled);
      return React.createElement("div", null, props.children);
    },
  };
});

vi.mock("../../connection/onboarding", () => ({
  scanPairing: { kind: "scan-pairing" },
}));

vi.mock("../../connection/runtime", () => ({
  isAppSharePairingAvailable: () => harness.available,
}));

vi.mock("../../state/use-atom-command", () => ({
  useAtomCommand: () => async (input: { anchorTag: number; copy?: Record<string, string> }) => {
    harness.scanCalls.push(input);
    return harness.pending ?? harness.result;
  },
}));

function setup(onClose: () => void = () => {}) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(<PairEnvironmentSheet onClose={onClose} />));
  return {
    container,
    press: async (label: string) => {
      const button = [...container.querySelectorAll("button")].find(
        (candidate) => candidate.textContent === label,
      );
      if (button === undefined) throw new Error(`No button ${label}`);
      await act(async () => {
        button.click();
      });
    },
    button: (label: string) =>
      [...container.querySelectorAll("button")].find(
        (candidate) => candidate.textContent === label,
      ) ?? null,
    text: () => container.textContent ?? "",
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  harness.available = false;
  harness.anchorTag = null;
  harness.scanCalls.length = 0;
  harness.result = undefined;
  harness.pending = undefined;
  harness.sheetDismissDisabled.length = 0;
});

it("has no text ingress and names no scan when the capability is absent", () => {
  using sheet = setup();
  expect(sheet.container.querySelector("input, textarea")).toBeNull();
  expect(sheet.container.querySelectorAll("button")).toHaveLength(0);
  expect(sheet.text()).toContain("Pair this device from your Mac.");
  expect(sheet.text()).not.toContain("Scan");
});

it("has no text ingress and mounts the anchor when the capability is true", () => {
  harness.available = true;
  using sheet = setup();
  expect(sheet.container.querySelector("input, textarea")).toBeNull();
  expect(sheet.text()).not.toContain("Address or pairing link");
  expect(sheet.text()).not.toContain("Pairing code");
});

it("keeps Scan disabled until the anchor reports an exact positive int32 tag", () => {
  harness.available = true;
  for (const tag of [null, 0, -1, 1.5, 2 ** 31, true, "5"]) {
    harness.anchorTag = tag;
    using sheet = setup();
    expect(sheet.button("Scan your Mac's code")?.disabled, String(tag)).toBe(true);
  }
  harness.anchorTag = 42;
  using sheet = setup();
  expect(sheet.button("Scan your Mac's code")?.disabled).toBe(false);
});

it("sends the mounted tag once, disables dismissal while pending and closes on success", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  let resolve!: (value: unknown) => void;
  harness.pending = new Promise((done) => {
    resolve = done;
  });
  let closed = 0;
  using sheet = setup(() => {
    closed += 1;
  });
  await act(async () => {
    sheet.button("Scan your Mac's code")?.click();
  });
  expect(harness.scanCalls).toEqual([
    { anchorTag: 42, copy: expect.objectContaining({ screenTitle: "Pair a Mac" }) },
  ]);
  expect(harness.sheetDismissDisabled.at(-1)).toBe(true);

  await act(async () => {
    resolve({ _tag: "Success", value: "appshare-mac-1-node" });
    await harness.pending;
  });
  expect(closed).toBe(1);
  expect(harness.sheetDismissDisabled.at(-1)).toBe(false);
});

it("shows fixed anchor copy and never the native code", async () => {
  const { AppShareError } = await import("@t3tools/client-runtime/connection").then(
    (module) => module.AppShareConnection,
  );
  const Cause = await import("effect/Cause");
  harness.available = true;
  harness.anchorTag = 42;
  harness.result = {
    _tag: "Failure",
    cause: Cause.fail(
      new AppShareError({ op: "scanAndPair", code: "anchor-unavailable", detail: "native text" }),
    ),
  };
  using sheet = setup();
  await sheet.press("Scan your Mac's code");
  expect(sheet.text()).toContain("Couldn't open the scanner here. Try again.");
  expect(sheet.text()).not.toContain("anchor-unavailable");
  expect(sheet.text()).not.toContain("native text");
});

it("keeps a genuinely saved Mac truthful when the JS record fails", async () => {
  const Cause = await import("effect/Cause");
  harness.available = true;
  harness.anchorTag = 42;
  harness.result = { _tag: "Failure", cause: Cause.fail(new Error("registry lease lost")) };
  using sheet = setup();
  await sheet.press("Scan your Mac's code");
  expect(sheet.text()).toContain(
    "Your Mac is saved on this device but wasn't added. Scan again to finish.",
  );
  expect(sheet.text()).not.toContain("Connected");
  expect(sheet.text()).not.toContain("registry lease lost");
});
