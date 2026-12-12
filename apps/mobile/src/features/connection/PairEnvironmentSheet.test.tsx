import { act } from "react";
import type { ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterAll, afterEach, expect, it, vi } from "vite-plus/test";

import { PairEnvironmentSheet } from "./PairEnvironmentSheet";

const harness = vi.hoisted(() => ({
  platform: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
  available: false,
  local: false,
  present: vi.fn(),
  cancel: vi.fn(),
  anchorTag: null as unknown,
  anchorTestIDs: [] as Array<string | undefined>,
  scanCalls: [] as Array<{ anchorTag: number; mountToken: string; copy?: Record<string, string> }>,
  result: undefined as unknown,
  pending: undefined as Promise<unknown> | undefined,
  respond: undefined as ((input: unknown) => Promise<unknown>) | undefined,
  sheetDismissDisabled: [] as Array<boolean | undefined>,
}));

vi.hoisted(() => {
  // PairingAnchor looks up the Android view while its module is imported.
  vi.stubGlobal("expo", {
    getViewConfig: (moduleName: string, viewName?: string) =>
      moduleName === (harness.platform === "android" ? "AppShareHome" : "AppShareNetwork") && viewName === "PairingAnchor" ? {} : null,
  });
});

afterAll(() => {
  vi.unstubAllGlobals();
});

vi.mock("expo", async () => {
  const React = await import("react");
  return {
    requireOptionalNativeModule: () => ({
      isHomePairingAvailable: () => harness.local,
      presentHomePairing: harness.present,
      cancelHomePairing: harness.cancel,
      listHomeMacs: vi.fn(),
      forgetHomeMac: vi.fn(),
    }),
    requireNativeView: () =>
      React.forwardRef(function FakeAnchor(
        props: { readonly onLayout?: () => void; readonly testID?: string },
        ref: unknown,
      ) {
        React.useImperativeHandle(ref as never, () => ({ fakeAnchor: true }), []);
        React.useEffect(() => {
          harness.anchorTestIDs.push(props.testID);
          props.onLayout?.();
        }, [props.onLayout, props.testID]);
        return null;
      }),
  };
});

vi.mock("@react-navigation/native", () => {
  const navigation = { isFocused: () => true, addListener: () => () => {} };
  return { useNavigation: () => navigation };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: { OS: harness.platform, Version: 34 },
    AppState: { currentState: "active", isAvailable: false },
    Pressable: ({ onPress, disabled, children }: {
      onPress: () => void; disabled?: boolean; children: ReactNode;
    }) => <button disabled={disabled} onClick={onPress}>{children}</button>,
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

vi.mock("./ConnectionScrollView", () => ({
  ConnectionScrollView: ({ children }: { readonly children: ReactNode }) => <div>{children}</div>,
}));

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
  useAtomCommand:
    () =>
    async (input: { anchorTag: number; mountToken: string; copy?: Record<string, string> }) => {
      harness.scanCalls.push(input);
      return harness.respond === undefined
        ? (harness.pending ?? harness.result)
        : await harness.respond(input);
    },
}));

function setup(onClose: () => void = () => {}) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  const onSaved = vi.fn();
  act(() => root.render(<PairEnvironmentSheet onClose={onClose} onSaved={onSaved} />));
  const button = (label: string) =>
    [...container.querySelectorAll("button")].find(
      (candidate) => candidate.textContent === label,
    ) ?? null;
  return {
    container,
    onSaved,
    button,
    press: async (label: string) => {
      const target = button(label);
      if (target === null) throw new Error(`No button ${label}`);
      await act(async () => {
        target.click();
      });
    },
    text: () => container.textContent ?? "",
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

const registered = { _tag: "Success", value: { _tag: "registered", environmentId: "mac" } };

afterEach(() => {
  harness.available = false;
  harness.local = false;
  harness.present.mockReset();
  harness.cancel.mockReset();
  harness.anchorTag = null;
  harness.anchorTestIDs.length = 0;
  harness.scanCalls.length = 0;
  harness.result = undefined;
  harness.pending = undefined;
  harness.respond = undefined;
  harness.sheetDismissDisabled.length = 0;
});

it("has no text ingress and shows neutral unavailable copy when the capability is absent", () => {
  using sheet = setup();
  expect(sheet.container.querySelector("input, textarea")).toBeNull();
  expect(
    Array.from(sheet.container.querySelectorAll("button"), (button) => button.textContent),
  ).toEqual(harness.platform === "android" ? ["Close"] : []);
  expect(sheet.text()).toContain("Pairing isn't available in this build.");
  expect(sheet.text()).not.toContain("Scan");
});

it("starts only the native local chooser on Find and retires its exact request on dismissal", async () => {
  harness.local = true;
  harness.available = true;
  harness.anchorTag = 42;
  const closed = vi.fn();
  const result = { status: "saved", macId: "0123456789ABCDEF" };
  harness.present.mockResolvedValueOnce(result);
  using sheet = setup(closed);
  expect(harness.present).not.toHaveBeenCalled();
  expect(Boolean(sheet.button("Scan your Mac's code"))).toBe(harness.platform === "ios");
  await sheet.press("Find nearby Macs");
  const request = harness.present.mock.calls[0]![0];
  expect(Object.keys(request).sort()).toEqual(["anchorTag", "copy", "mountToken", "requestId"]);
  expect(request.anchorTag).toBe(42);
  expect(request.mountToken).toBe(harness.anchorTestIDs.at(-1));
  expect(Object.keys(request.copy).sort()).toEqual([
    "accept", "cancel", "choose", "compare", "decline", "permission", "scan",
    "unconfirmed", "unverified", "waiting",
  ]);
  expect(sheet.onSaved).toHaveBeenCalledOnce();
  expect(closed).toHaveBeenCalledOnce();
  expect(harness.scanCalls).toHaveLength(0);
  let settle!: (value: unknown) => void;
  harness.present.mockReturnValueOnce(new Promise((resolve) => { settle = resolve; }));
  const held = setup(closed);
  await held.press("Find nearby Macs");
  held[Symbol.dispose]();
  expect(harness.cancel).toHaveBeenCalledExactlyOnceWith(harness.present.mock.calls[1]![0].requestId);
  await act(async () => settle(result));
  expect(held.onSaved).not.toHaveBeenCalled();
  expect(closed).toHaveBeenCalledOnce();
});

const networkTest = it.runIf(harness.platform === "ios");

networkTest("has no text ingress and hides Scan until the anchor reports an exact int32 tag", () => {
  harness.available = true;
  for (const tag of [null, 0, -1, 1.5, 2 ** 31, true, "5"]) {
    harness.anchorTag = tag;
    using sheet = setup();
    expect(sheet.container.querySelector("input, textarea")).toBeNull();
    expect(sheet.button("Scan your Mac's code"), String(tag)).toBeNull();
  }
  harness.anchorTag = 42;
  using sheet = setup();
  expect(sheet.button("Scan your Mac's code")).not.toBeNull();
});

networkTest("sends the mounted tag once, disables dismissal while pending and closes on success", async () => {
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
    {
      anchorTag: 42,
      mountToken: expect.any(String),
      copy: expect.objectContaining({ screenTitle: "Pair a Mac" }),
    },
  ]);
  // The token the command names is the one the mounted view carries.
  expect(harness.anchorTestIDs.at(-1)).toBe(harness.scanCalls[0]!.mountToken);
  expect(harness.sheetDismissDisabled.at(-1)).toBe(true);
  if (harness.platform === "android") expect(sheet.button("Close")?.disabled).toBe(true);

  await act(async () => {
    resolve(registered);
    await harness.pending;
  });
  expect(sheet.onSaved).toHaveBeenCalledExactlyOnceWith();
  expect(closed).toBe(1);
  expect(harness.sheetDismissDisabled.at(-1)).toBe(false);
});

networkTest("guards two presses in one frame synchronously, before state re-renders", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  harness.pending = new Promise(() => {});
  using sheet = setup();
  const target = sheet.button("Scan your Mac's code")!;
  // The React props handler, called twice without a render in between: this is
  // the window the state-based disabled flag cannot cover.
  const propsKey = Object.keys(target).find((key) => key.startsWith("__reactProps$"));
  const onClick = (target as unknown as Record<string, { onClick: () => void }>)[propsKey!]!
    .onClick;
  await act(async () => {
    onClick();
    onClick();
  });
  expect(harness.scanCalls).toHaveLength(1);
});

networkTest("shows fixed anchor copy and never the native code", async () => {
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
  expect(sheet.onSaved).not.toHaveBeenCalled();
});

networkTest("keeps a genuinely saved Mac truthful when the JS record is missing", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  harness.result = { _tag: "Success", value: { _tag: "not-added", environmentId: "mac" } };
  using sheet = setup();
  await sheet.press("Scan your Mac's code");
  expect(sheet.text()).toContain(
    "Your Mac is saved on this device but wasn't added. Ask your Mac for a new code and scan again.",
  );
  expect(sheet.onSaved).toHaveBeenCalledExactlyOnceWith();
  expect(sheet.text()).not.toContain("Connected");
});

networkTest("says setup did not finish when the record exists but enabling failed", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  harness.result = { _tag: "Success", value: { _tag: "partial", environmentId: "mac" } };
  using sheet = setup();
  await sheet.press("Scan your Mac's code");
  expect(sheet.text()).toContain("Your Mac is saved and listed here, but setup didn't finish.");
  expect(sheet.onSaved).toHaveBeenCalledExactlyOnceWith();
  expect(sheet.text()).not.toContain("Connected");
});

networkTest("does not claim a platform-owned record was added", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  harness.result = { _tag: "Success", value: { _tag: "skipped", environmentId: "mac" } };
  using sheet = setup();
  await sheet.press("Scan your Mac's code");
  expect(sheet.text()).toContain("managed by the platform and wasn't added here.");
  expect(sheet.onSaved).toHaveBeenCalledExactlyOnceWith();
  expect(sheet.text()).not.toContain("Connected");
});

networkTest("does not let a stale completion dismiss a newer sheet", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  const held: Array<(value: unknown) => void> = [];
  harness.respond = () =>
    new Promise((resolve) => {
      held.push(resolve);
    });
  let closedA = 0;
  let closedB = 0;
  const a = setup(() => {
    closedA += 1;
  });
  await act(async () => {
    a.button("Scan your Mac's code")?.click();
  });
  // The first mount disappears while its scan is held.
  a[Symbol.dispose]();
  const b = setup(() => {
    closedB += 1;
  });
  await act(async () => {
    b.button("Scan your Mac's code")?.click();
  });
  await act(async () => {
    held[0]!(registered);
  });
  expect(a.onSaved).not.toHaveBeenCalled();
  expect(closedA).toBe(0);
  expect(closedB).toBe(0);
  await act(async () => {
    held[1]!(registered);
  });
  expect(closedB).toBe(1);
  b[Symbol.dispose]();
});

networkTest("stays silent on an interrupt and generic on a defect", async () => {
  const Cause = await import("effect/Cause");
  harness.available = true;
  harness.anchorTag = 42;
  harness.result = { _tag: "Failure", cause: Cause.interrupt(0) };
  using interrupted = setup();
  await interrupted.press("Scan your Mac's code");
  expect(interrupted.text()).not.toContain("saved");
  expect(interrupted.text()).not.toContain("didn't finish");

  harness.result = { _tag: "Failure", cause: Cause.die(new Error("boom")) };
  using defect = setup();
  await defect.press("Scan your Mac's code");
  expect(defect.text()).toContain("Pairing didn't finish. Try again.");
  expect(defect.text()).not.toContain("boom");
});
