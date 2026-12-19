/**
 * The Mirror update line's control notice: the banner settles into the short
 * chip after four seconds, hidden state cancels and restarts the timer, and
 * only a control notice ever uses the chip path.
 */

import { act, type CSSProperties, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({
  announce: vi.fn(),
}));

vi.mock("react-native", () => {
  const View = ({
    children,
    style,
    testID,
    pointerEvents,
    className,
    accessibilityElementsHidden,
    importantForAccessibility,
  }: {
    children?: ReactNode;
    style?: unknown;
    testID?: string;
    pointerEvents?: string;
    className?: string;
    accessibilityElementsHidden?: boolean;
    importantForAccessibility?: string;
  }) => (
    <div
      data-testid={testID}
      data-pointer-events={pointerEvents}
      data-class={className}
      data-important={importantForAccessibility}
      aria-hidden={
        accessibilityElementsHidden === true || importantForAccessibility === "no-hide-descendants"
          ? "true"
          : undefined
      }
      style={style as CSSProperties | undefined}
    >
      {children}
    </div>
  );
  return {
    View,
    AccessibilityInfo: { announceForAccessibility: native.announce },
    AppState: { currentState: "active" },
  };
});

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityLabel,
    numberOfLines,
    adjustsFontSizeToFit,
    className,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    numberOfLines?: number;
    adjustsFontSizeToFit?: boolean;
    className?: string;
  }) => (
    <span
      aria-label={accessibilityLabel}
      data-number-of-lines={numberOfLines}
      data-adjusts-font-size-to-fit={adjustsFontSizeToFit === true ? "true" : undefined}
      data-class={className}
    >
      {children}
    </span>
  ),
}));

import { mirrorStatusCopy } from "./mirrorCopy";
import { MIRROR_CONTROL_COLLAPSE_MS } from "./mirrorNoticeLayout";
import { MirrorUpdate, useMirrorUpdate } from "./MirrorUpdate";

const PICTURE = { x: 0, y: 100, width: 400, height: 600 } as const;
const NO_PADDING = { top: 0, right: 0, bottom: 0, left: 0 } as const;
const TAKEN = "Another device is using this Mac. Tap to take control.";
const TAKEN_CHIP = "Another device has control";
const STOPPED = "Control is off on your Mac. Choose Allow Control there.";
const STOPPED_CHIP = "Control is off";

type UpdateProps = Parameters<typeof MirrorUpdate>[0];
type Update = UpdateProps["update"];

const isRouteActive = () => true;

function updateProps(overrides: Partial<UpdateProps> = {}): UpdateProps {
  return {
    update: { text: TAKEN, slow: false, kind: "control" },
    hidden: false,
    picture: PICTURE,
    padding: NO_PADDING,
    bottom: 844,
    fontScale: 1,
    chip: TAKEN_CHIP,
    ...overrides,
  };
}

async function mountUpdate(initial: UpdateProps) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const render = (props: UpdateProps) => act(async () => root.render(<MirrorUpdate {...props} />));
  await render(initial);
  return {
    container,
    render,
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
    banner: () => container.querySelector<HTMLElement>('[data-testid="mirror-notice"]'),
    chip: () => container.querySelector<HTMLElement>('[data-testid="mirror-notice-chip"]'),
  };
}

async function readUpdate(input: Parameters<typeof useMirrorUpdate>[0]) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  let value: ReturnType<typeof useMirrorUpdate> = null;
  function Probe() {
    value = useMirrorUpdate(input);
    return null;
  }
  await act(async () => root.render(<Probe />));
  await act(async () => root.unmount());
  vi.unstubAllGlobals();
  return value;
}

const kindCases: ReadonlyArray<{
  readonly name: string;
  readonly input: Parameters<typeof useMirrorUpdate>[0];
  readonly expected: ReturnType<typeof useMirrorUpdate>;
}> = [
  {
    name: "action outranks wait, pending, control and slow",
    input: {
      action: "Action",
      wait: "Wait",
      pending: "Pending",
      control: "Control",
      slow: true,
      hidden: false,
      isRouteActive,
    },
    expected: { text: "Action", slow: false, kind: "action" },
  },
  {
    name: "wait outranks pending, control and slow",
    input: {
      action: null,
      wait: "Wait",
      pending: "Pending",
      control: "Control",
      slow: true,
      hidden: false,
      isRouteActive,
    },
    expected: { text: "Wait", slow: false, kind: "wait" },
  },
  {
    name: "pending outranks control and slow",
    input: {
      action: null,
      wait: null,
      pending: "Pending",
      control: "Control",
      slow: true,
      hidden: false,
      isRouteActive,
    },
    expected: { text: "Pending", slow: false, kind: "pending" },
  },
  {
    name: "control outranks slow and is never marked slow",
    input: {
      action: null,
      wait: null,
      pending: null,
      control: "Control",
      slow: true,
      hidden: false,
      isRouteActive,
    },
    expected: { text: "Control", slow: false, kind: "control" },
  },
  {
    name: "slow owns the slow flag and the fixed slow-link sentence",
    input: {
      action: null,
      wait: null,
      pending: null,
      control: null,
      slow: true,
      hidden: false,
      isRouteActive,
    },
    expected: { text: mirrorStatusCopy.slowLink(), slow: true, kind: "slow" },
  },
  {
    name: "no line returns null",
    input: {
      action: null,
      wait: null,
      pending: null,
      control: null,
      slow: false,
      hidden: false,
      isRouteActive,
    },
    expected: null,
  },
];

test.each(kindCases)("useMirrorUpdate: $name", async ({ input, expected }) => {
  expect(await readUpdate(input)).toEqual(expected);
});

test("a control notice shows its full banner then settles into the short chip", async () => {
  vi.useFakeTimers();
  const ui = await mountUpdate(updateProps());
  try {
    expect(ui.banner()).not.toBeNull();
    expect(ui.chip()).toBeNull();
    expect(ui.banner()!.textContent).toBe(TAKEN);
    // Defaults: safeTop 0 and no bar keep the banner 12 pt inside the stream.
    expect(Number.parseFloat(ui.banner()!.style.left)).toBe(12);
    expect(Number.parseFloat(ui.banner()!.style.top)).toBe(112);
    expect(Number.parseFloat(ui.banner()!.style.width)).toBe(376);
    expect(Number.parseFloat(ui.banner()!.style.height)).toBe(176);
    expect(ui.banner()!.dataset.pointerEvents).toBe("none");
    expect(ui.banner()!.getAttribute("data-important")).toBe("auto");
    const bannerText = ui.banner()!.querySelector("span")!;
    expect(bannerText.getAttribute("aria-label")).toBe(TAKEN);
    expect(bannerText.getAttribute("data-number-of-lines")).toBe("2");
    expect(bannerText.getAttribute("data-class")).toContain("text-sm");

    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_CONTROL_COLLAPSE_MS - 1));
    expect(ui.banner()).not.toBeNull();
    expect(ui.chip()).toBeNull();

    await act(async () => vi.advanceTimersByTimeAsync(1));
    expect(ui.banner()).toBeNull();
    const settled = ui.chip();
    expect(settled).not.toBeNull();
    expect(settled!.textContent).toBe(TAKEN_CHIP);
    expect(Number.parseFloat(settled!.style.left)).toBe(168);
    expect(Number.parseFloat(settled!.style.top)).toBe(112);
    expect(Number.parseFloat(settled!.style.width)).toBe(220);
    expect(Number.parseFloat(settled!.style.height)).toBe(28);
    expect(settled!.dataset.pointerEvents).toBe("none");
    expect(settled!.getAttribute("data-class")).toContain("justify-center");
    const settledText = settled!.querySelector("span")!;
    expect(settledText.getAttribute("aria-label")).toBe(TAKEN);
    expect(settledText.getAttribute("data-number-of-lines")).toBe("1");
    expect(settledText.getAttribute("data-class")).toContain("text-xs");

    // Explicit safeTop and an edge bar are passed through to the settled chip.
    await ui.render(
      updateProps({
        picture: { x: 0, y: 0, width: 400, height: 800 },
        safeTop: 47,
        bar: { edge: "left", rect: { x: 0, y: 0, width: 50, height: 800 } },
      }),
    );
    const anchored = ui.chip();
    expect(anchored).not.toBeNull();
    expect(Number.parseFloat(anchored!.style.left)).toBe(58);
    expect(Number.parseFloat(anchored!.style.top)).toBe(59);
  } finally {
    await ui.dispose();
    vi.useRealTimers();
  }
});

function withoutChip(props: UpdateProps): UpdateProps {
  const { chip: _chip, ...rest } = props;
  return rest;
}

const legacyCases: ReadonlyArray<{
  readonly name: string;
  readonly update: Update;
  readonly props: Partial<Pick<UpdateProps, "chip">>;
  readonly testId: "mirror-notice" | "mirror-slow-link";
}> = [
  {
    name: "action with a chip",
    update: { text: "Action line", slow: false, kind: "action" },
    props: { chip: "Ignored chip" },
    testId: "mirror-notice",
  },
  {
    name: "wait with a chip",
    update: { text: "Wait line", slow: false, kind: "wait" },
    props: { chip: "Ignored chip" },
    testId: "mirror-notice",
  },
  {
    name: "pending with a chip",
    update: { text: "Pending line", slow: false, kind: "pending" },
    props: { chip: "Ignored chip" },
    testId: "mirror-notice",
  },
  {
    name: "slow with a chip",
    update: { text: mirrorStatusCopy.slowLink(), slow: true, kind: "slow" },
    props: { chip: "Ignored chip" },
    testId: "mirror-slow-link",
  },
  {
    name: "control with a null chip",
    update: { text: TAKEN, slow: false, kind: "control" },
    props: { chip: null },
    testId: "mirror-notice",
  },
  {
    name: "control with no chip",
    update: { text: TAKEN, slow: false, kind: "control" },
    props: {},
    testId: "mirror-notice",
  },
];

test.each(legacyCases)(
  "a $name stays the full legacy notice",
  async ({ update, props, testId }) => {
    vi.useFakeTimers();
    const ui = await mountUpdate(
      "chip" in props ? updateProps({ update, ...props }) : withoutChip(updateProps({ update })),
    );
    try {
      const notice = () => ui.container.querySelector<HTMLElement>(`[data-testid="${testId}"]`);
      expect(notice()?.textContent).toBe(update.text);
      expect(ui.chip()).toBeNull();
      await act(async () => vi.advanceTimersByTimeAsync(MIRROR_CONTROL_COLLAPSE_MS + 1_000));
      expect(notice()?.textContent).toBe(update.text);
      expect(ui.chip()).toBeNull();
      expect(ui.container.textContent).not.toContain("Ignored chip");
    } finally {
      await ui.dispose();
      vi.useRealTimers();
    }
  },
);

test("a hidden control notice stays hidden and starts no settle timer", async () => {
  vi.useFakeTimers();
  const ui = await mountUpdate(updateProps({ hidden: true }));
  try {
    expect(ui.banner()).not.toBeNull();
    expect(ui.chip()).toBeNull();
    expect(ui.banner()!.style.opacity).toBe("0");
    expect(ui.banner()!.getAttribute("aria-hidden")).toBe("true");
    expect(ui.banner()!.getAttribute("data-important")).toBe("no-hide-descendants");

    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_CONTROL_COLLAPSE_MS * 2));
    expect(ui.banner()).not.toBeNull();
    expect(ui.chip()).toBeNull();
    expect(ui.banner()!.style.opacity).toBe("0");

    await ui.render(updateProps({ hidden: false }));
    expect(ui.banner()!.style.opacity).toBe("1");
    expect(ui.banner()!.getAttribute("aria-hidden")).toBeNull();
    expect(ui.banner()!.getAttribute("data-important")).toBe("auto");
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_CONTROL_COLLAPSE_MS - 1));
    expect(ui.banner()).not.toBeNull();
    expect(ui.chip()).toBeNull();
    await act(async () => vi.advanceTimersByTimeAsync(1));
    expect(ui.chip()).not.toBeNull();
  } finally {
    await ui.dispose();
    vi.useRealTimers();
  }
});

test("hiding mid-count cancels the wait and unhiding restarts the full four seconds", async () => {
  vi.useFakeTimers();
  const ui = await mountUpdate(updateProps());
  try {
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_CONTROL_COLLAPSE_MS / 2));
    expect(ui.chip()).toBeNull();
    await ui.render(updateProps({ hidden: true }));
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_CONTROL_COLLAPSE_MS * 2));
    expect(ui.banner()).not.toBeNull();
    expect(ui.chip()).toBeNull();

    await ui.render(updateProps({ hidden: false }));
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_CONTROL_COLLAPSE_MS - 1));
    expect(ui.banner()).not.toBeNull();
    expect(ui.chip()).toBeNull();
    await act(async () => vi.advanceTimersByTimeAsync(1));
    expect(ui.chip()).not.toBeNull();
  } finally {
    await ui.dispose();
    vi.useRealTimers();
  }
});

test("switching control text remounts the notice as a fresh banner before its new chip", async () => {
  vi.useFakeTimers();
  const ui = await mountUpdate(updateProps());
  try {
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_CONTROL_COLLAPSE_MS));
    expect(ui.chip()?.textContent).toBe(TAKEN_CHIP);

    await ui.render(
      updateProps({
        update: { text: STOPPED, slow: false, kind: "control" },
        chip: STOPPED_CHIP,
      }),
    );
    expect(ui.banner()?.textContent).toBe(STOPPED);
    expect(ui.chip()).toBeNull();
    expect(ui.banner()!.querySelector("span")!.getAttribute("aria-label")).toBe(STOPPED);

    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_CONTROL_COLLAPSE_MS - 1));
    expect(ui.banner()?.textContent).toBe(STOPPED);
    expect(ui.chip()).toBeNull();
    await act(async () => vi.advanceTimersByTimeAsync(1));
    expect(ui.banner()).toBeNull();
    expect(ui.chip()?.textContent).toBe(STOPPED_CHIP);
    expect(ui.chip()!.querySelector("span")!.getAttribute("aria-label")).toBe(STOPPED);
  } finally {
    await ui.dispose();
    vi.useRealTimers();
  }
});

// Layout pins for the legacy notice band (#334): inset, compact threshold,
// line budget, clamps and padding. The notice owns the whole band; no zoom
// badge reserves a corner of it.

const LAYOUT_PICTURE = { x: 10, y: 100, width: 400, height: 500 } as const;
const LAYOUT_PADDING = { top: 0, right: 0, bottom: 0, left: 0 } as const;
const LAYOUT_UPDATE = { text: "Working", slow: false, kind: "action" as const };

function setupLayout() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  return {
    async render(props: Parameters<typeof MirrorUpdate>[0]) {
      await act(async () => root.render(<MirrorUpdate {...props} />));
      const outer = container.querySelector<HTMLElement>("[data-testid]")!;
      const inner = outer.firstElementChild as HTMLElement;
      const text = container.querySelector<HTMLElement>("span")!;
      return { outer, inner, text };
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

const layoutCases: ReadonlyArray<{
  readonly name: string;
  readonly picture?: typeof LAYOUT_PICTURE;
  readonly padding?: Partial<typeof LAYOUT_PADDING>;
  readonly bottom?: number;
  readonly fontScale?: number;
  readonly hidden?: boolean;
  readonly update?: Update;
  readonly testId: "mirror-notice" | "mirror-slow-link";
  readonly left: number;
  readonly top: number;
  readonly width: number;
  readonly height: number;
  readonly opacity: number;
  readonly compact: boolean;
  readonly lines: number;
  readonly adjusts: boolean;
}> = [
  {
    name: "a roomy band keeps the 12 pt inset and clamps its copy at four lines",
    testId: "mirror-notice",
    left: 22,
    top: 112,
    width: 376,
    height: 476,
    opacity: 1,
    compact: false,
    lines: 4,
    adjusts: false,
  },
  {
    name: "an exact 64 pt band keeps the inset",
    picture: { ...LAYOUT_PICTURE, height: 64 },
    testId: "mirror-notice",
    left: 22,
    top: 112,
    width: 376,
    height: 40,
    opacity: 1,
    compact: false,
    lines: 1,
    adjusts: false,
  },
  {
    name: "a 63 pt band drops the inset",
    picture: { ...LAYOUT_PICTURE, height: 63 },
    testId: "mirror-notice",
    left: 22,
    top: 100,
    width: 376,
    height: 63,
    opacity: 1,
    compact: false,
    lines: 2,
    adjusts: false,
  },
  {
    name: "a compact band drops its vertical padding and keeps one line",
    picture: { ...LAYOUT_PICTURE, height: 30 },
    testId: "mirror-notice",
    left: 22,
    top: 100,
    width: 376,
    height: 30,
    opacity: 1,
    compact: true,
    lines: 1,
    adjusts: false,
  },
  {
    name: "a band shorter than one line shrinks its text to fit",
    picture: { ...LAYOUT_PICTURE, height: 20 },
    testId: "mirror-notice",
    left: 22,
    top: 100,
    width: 376,
    height: 20,
    opacity: 1,
    compact: true,
    lines: 1,
    adjusts: true,
  },
  {
    name: "a larger font scale makes the band compact sooner",
    picture: { ...LAYOUT_PICTURE, height: 50 },
    fontScale: 2,
    testId: "mirror-notice",
    left: 22,
    top: 100,
    width: 376,
    height: 50,
    opacity: 1,
    compact: true,
    lines: 1,
    adjusts: false,
  },
  {
    name: "clamps the bottom to the stage height",
    bottom: 250,
    testId: "mirror-notice",
    left: 22,
    top: 112,
    width: 376,
    height: 126,
    opacity: 1,
    compact: false,
    lines: 4,
    adjusts: false,
  },
  {
    name: "clamps the bottom to the panel padding",
    padding: { bottom: 450 },
    testId: "mirror-notice",
    left: 22,
    top: 100,
    width: 376,
    height: 50,
    opacity: 1,
    compact: false,
    lines: 1,
    adjusts: false,
  },
  {
    name: "applies top and side padding",
    padding: { top: 30, left: 5, right: 5 },
    testId: "mirror-notice",
    left: 27,
    top: 142,
    width: 366,
    height: 446,
    opacity: 1,
    compact: false,
    lines: 4,
    adjusts: false,
  },
  {
    name: "clamps a narrow band's width at zero",
    picture: { ...LAYOUT_PICTURE, width: 20 },
    testId: "mirror-notice",
    left: 22,
    top: 112,
    width: 0,
    height: 476,
    opacity: 1,
    compact: false,
    lines: 4,
    adjusts: false,
  },
  {
    name: "hides without unmounting the notice",
    hidden: true,
    testId: "mirror-notice",
    left: 22,
    top: 112,
    width: 376,
    height: 476,
    opacity: 0,
    compact: false,
    lines: 4,
    adjusts: false,
  },
  {
    name: "marks the slow-link notice",
    update: { text: "Slow connection. The picture may lag.", slow: true, kind: "slow" },
    testId: "mirror-slow-link",
    left: 22,
    top: 112,
    width: 376,
    height: 476,
    opacity: 1,
    compact: false,
    lines: 4,
    adjusts: false,
  },
];

test.each(layoutCases)("legacy notice layout: $name", async (row) => {
  const ui = setupLayout();
  try {
    const update = row.update ?? LAYOUT_UPDATE;
    const { outer, inner, text } = await ui.render({
      update,
      hidden: row.hidden ?? false,
      picture: row.picture ?? LAYOUT_PICTURE,
      padding: { ...LAYOUT_PADDING, ...row.padding },
      bottom: row.bottom ?? 700,
      fontScale: row.fontScale ?? 1,
    });
    expect(outer.getAttribute("data-testid")).toBe(row.testId);
    expect(outer.dataset.pointerEvents).toBe("none");
    expect(Number.parseFloat(outer.style.left)).toBe(row.left);
    expect(Number.parseFloat(outer.style.top)).toBe(row.top);
    expect(Number.parseFloat(outer.style.width)).toBe(row.width);
    expect(Number.parseFloat(outer.style.height)).toBe(row.height);
    expect(Number.parseFloat(outer.style.opacity)).toBe(row.opacity);
    expect(outer.getAttribute("aria-hidden")).toBe(row.hidden === true ? "true" : null);
    expect(outer.dataset.important).toBe(row.hidden === true ? "no-hide-descendants" : "auto");
    expect(inner.dataset.class).toContain(row.compact ? "py-0" : "py-2");
    expect(text.textContent).toBe(update.text);
    expect(Number(text.getAttribute("data-number-of-lines"))).toBe(row.lines);
    expect(text.getAttribute("data-adjusts-font-size-to-fit") === "true").toBe(row.adjusts);
  } finally {
    await ui.dispose();
  }
});
