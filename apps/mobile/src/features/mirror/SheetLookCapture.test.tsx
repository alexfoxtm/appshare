// @vitest-environment jsdom
// oxlint-disable-next-line t3code/no-dom-test-environment -- temporary look harness for the r13-sheet-look lane, deleted after capture

import { act, type ReactElement } from "react";
import { createRoot } from "react-dom/client";
import { it, vi } from "vite-plus/test";
import { writeFileSync } from "node:fs";
import { DEFAULT_MOBILE_THEME_ID, getMobileThemeVariables } from "@t3tools/shared/mobileTheme";

import { MirrorWindowChooser } from "./MirrorWindowChooser";
import { SendFilesView } from "../send-files/SendFilesView";
import type { WindowChoice } from "../../../modules/appshare-mirror/src/index.ts";

const harness = vi.hoisted(() => ({
  icons: [] as { offerId: string; choiceId: string; uri: string }[],
  painted: new Set<string>(),
}));

vi.mock("./useWindowArtwork", () => ({
  useWindowArtwork: () => ({
    subscribe: (_listener: () => void) => () => {},
    icons: () => harness.icons,
    add: () => {},
    painted: harness.painted,
  }),
}));

vi.mock("react-native", () => {
  const unitless = new Set([
    "flex",
    "flexGrow",
    "flexShrink",
    "opacity",
    "zIndex",
    "fontWeight",
    "aspectRatio",
  ]);
  type Style = Record<string, unknown> | undefined | null | (Record<string, unknown> | null)[];
  const toCss = (style: Style): Record<string, unknown> | undefined => {
    if (style == null) return undefined;
    if (Array.isArray(style)) return Object.assign({}, ...style.map((one) => toCss(one)));
    const out: Record<string, unknown> = {};
    for (const [key, value] of Object.entries(style)) {
      if (value == null) continue;
      if (key === "paddingHorizontal") {
        out.paddingLeft = value;
        out.paddingRight = value;
      } else if (key === "paddingVertical") {
        out.paddingTop = value;
        out.paddingBottom = value;
      } else {
        out[key] = typeof value === "number" && !unitless.has(key) ? `${value}px` : value;
      }
    }
    return out;
  };
  const View = ({ children, className, style }: Record<string, unknown>) => (
    <div className={className as string} style={toCss(style as Style)}>
      {children as ReactElement}
    </div>
  );
  const Text = ({
    children,
    className,
    style,
    numberOfLines,
  }: Record<string, unknown>) => (
    <span
      className={className as string}
      data-lines={numberOfLines as number}
      style={Object.assign(
        numberOfLines
          ? {
              display: "-webkit-box",
              WebkitBoxOrient: "vertical",
              WebkitLineClamp: numberOfLines as number,
              overflow: "hidden",
            }
          : {},
        toCss(style as Style),
      )}
    >
      {children as ReactElement}
    </span>
  );
  const TextInput = ({ className, style, accessibilityLabel, placeholder, value }: Record<string, unknown>) => (
    <input
      className={className as string}
      style={toCss(style as Style)}
      aria-label={accessibilityLabel as string}
      placeholder={placeholder as string}
      value={value as string}
      readOnly
    />
  );
  const Pressable = ({ children, className, style, accessibilityLabel, accessibilityState, disabled }: Record<string, unknown>) => (
    <button
      type="button"
      className={className as string}
      style={toCss(style as Style)}
      aria-label={accessibilityLabel as string}
      aria-selected={(accessibilityState as { selected?: boolean } | undefined)?.selected}
      disabled={disabled as boolean}
    >
      {typeof children === "function" ? (children as (state: { pressed: boolean }) => ReactElement)({ pressed: false }) : (children as ReactElement)}
    </button>
  );
  const ScrollView = ({ children, className, contentContainerStyle, horizontal }: Record<string, unknown>) => (
    <div data-scroll={horizontal ? "x" : "y"} className={className as string}>
      <div style={toCss(contentContainerStyle as Style)}>{children as ReactElement}</div>
    </div>
  );
  const ActivityIndicator = ({ style }: Record<string, unknown>) => (
    <span data-spinner="true" style={toCss(style as Style)} />
  );
  const Platform = { OS: "ios", isPad: false, select: (values: Record<string, unknown>) => values.ios ?? values.default };
  return { View, Text, TextInput, Pressable, ScrollView, ActivityIndicator, Platform };
});

vi.mock("expo", () => ({
  Platform: { OS: "ios" },
  requireNativeView: () => () => null,
  requireOptionalNativeModule: () => null,
}));

vi.mock("expo-image", () => ({
  Image: ({ source, style }: { source?: { uri?: string }; style?: unknown }) => (
    <img alt="" src={source?.uri} style={style as Record<string, string> | undefined} />
  ),
}));

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name, size, tintColorClassName }: { name: string; size?: number; tintColorClassName?: string }) => (
    <svg
      data-symbol={name}
      width={size ?? 18}
      height={size ?? 18}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth="1.8"
      className={(tintColorClassName ?? "").replace("accent-", "text-")}
    >
      <rect x="3" y="4" width="18" height="14" rx="2" />
      <path d="M8 21h8" />
    </svg>
  ),
}));

vi.mock("../../components/ui/AppActivityIndicator", () => ({
  AppActivityIndicator: ({ colorClassName }: { colorClassName?: string }) => (
    <span className={(colorClassName ?? "").replace("accent-", "text-")}>◌</span>
  ),
}));

vi.mock("../../native/NativeScrollViewMarker", () => ({
  NativeScrollView: ({ children, className, contentContainerStyle, horizontal }: Record<string, unknown>) => (
    <div data-scroll={horizontal ? "x" : "y"} className={className as string}>
      <div
        style={
          (Array.isArray(contentContainerStyle)
            ? Object.assign({}, ...(contentContainerStyle as unknown[]).filter(Boolean))
            : contentContainerStyle) as Record<string, unknown>
        }
      >
        {children as ReactElement}
      </div>
    </div>
  ),
}));

const OUT = "/Users/AleksandrSlobodanyuk/orca/tmp/appshare-r7-verified/r13-sheet-look/";

const ICON_COLORS = ["#0a84ff", "#ff375f", "#30d158", "#ff9f0a", "#bf5af2", "#64d2ff", "#ffd60a", "#ff453a"];

function iconUri(app: string): string {
  const color = ICON_COLORS[[...app].reduce((sum, letter) => sum + letter.charCodeAt(0), 0) % ICON_COLORS.length];
  const letter = app.trim().charAt(0).toUpperCase() || "?";
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><rect width="40" height="40" rx="9" fill="${color}"/><text x="20" y="27" font-family="Helvetica" font-size="20" font-weight="bold" fill="white" text-anchor="middle">${letter}</text></svg>`;
  return `data:image/svg+xml,${encodeURIComponent(svg)}`;
}

function holdArtwork(choices: readonly WindowChoice[]) {
  harness.icons = choices.map((choice) => ({ offerId: "offer-a", choiceId: choice.id, uri: iconUri(choice.app) }));
  harness.painted = new Set(harness.icons.map((icon) => icon.uri));
}

async function capture(element: ReactElement): Promise<string> {
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(element);
  });
  const html = container.innerHTML;
  await act(async () => {
    root.unmount();
  });
  return html;
}

const APPS = ["Safari", "Xcode", "Figma", "Slack", "Terminal", "Notes", "Photos", "Preview", "Mail", "Finder", "Chrome", "Music"];
const TITLES = [
  "Pull request #294",
  "MirrorStage.tsx",
  "Design review",
  "AppShare",
  "Project dashboard",
  "Notes",
  "Family photos",
  "Release notes",
  "Inbox",
  "Downloads",
  "Changelog",
  "Now playing",
];

function choice(id: string, app: string, title: string, detail?: string): WindowChoice {
  return { id, app, title, ...(detail === undefined ? {} : { detail }), kind: "window" };
}

function windows(count: number): WindowChoice[] {
  return Array.from({ length: count }, (_, index) =>
    choice(`w${index}`, APPS[index % APPS.length]!, `${TITLES[index % TITLES.length]}${index > 11 ? ` (${index + 1})` : ""}`),
  );
}

const LONG_APP = "Adobe Photoshop 2026 (Beta)";
const LONG_WINDOWS = [
  choice("l1", LONG_APP, "Quarterly-research-and-development-notes-December-2026-FINAL-updated-for-review.pdf"),
  choice("l2", LONG_APP, "Screenshot 2026-12-16 at 14.02.11.png", "Minimized"),
  choice("l3", "Microsoft PowerPoint", "AppShare design review — window chooser and send files on every screen size"),
  choice("l4", "Safari", "https://example.com/a/very/long/path/that/keeps/going/and/going/with/no/spaces/at/all"),
  choice("l5", "Terminal", "user@studio: ~/orca/workspaces/appshare-t3-fork-1210"),
  choice("l6", "Xcode", "MirrorWindowChooser.tsx"),
];

const VIEWPORTS = [
  ["phone-small", 320, 568, { top: 20, bottom: 0, left: 0, right: 0 }],
  ["phone-large-sideways", 932, 430, { top: 0, bottom: 21, left: 59, right: 59 }],
  ["tablet", 1024, 768, { top: 24, bottom: 20, left: 0, right: 0 }],
  ["tablet-half", 507, 768, { top: 24, bottom: 20, left: 0, right: 0 }],
  ["fold-closed", 344, 882, { top: 32, bottom: 24, left: 0, right: 0 }],
  ["fold-open", 780, 840, { top: 32, bottom: 24, left: 0, right: 0 }],
  ["duo-pane", 540, 720, { top: 24, bottom: 20, left: 0, right: 0 }],
] as const;

const SCALES = [1, 3.12];

const action = (label?: string) => (label ? { label, onPress: () => {} } : undefined);

const sendStates: [string, Parameters<typeof SendFilesView>[0]][] = [
  [
    "ready",
    {
      title: "Send to Studio",
      stateLine: "Files go to Downloads/AppShare on Studio.",
      guidance: [],
      items: [],
      primary: { label: "Choose Photos", onPress: () => {} },
      secondary: { label: "Choose Files", onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "waiting",
    {
      title: "Send to Studio",
      stateLine: "Connecting to Studio…",
      guidance: [],
      items: [],
      primary: { label: "Cancel", quiet: true, onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "picked",
    {
      title: "Send to Studio",
      guidance: ["You're on mobile data."],
      items: Array.from({ length: 8 }, (_, index) => ({
        id: String(index),
        name: ["clip.mov", "Family 🧑‍🧑‍🧒‍🧒.heic", "Quarterly-research-and-development-notes-December-2026-FINAL-updated-for-review.pdf", "مشروع الساحل 🌊.jpg"][index % 4]!,
        detail: "1 MB",
        action: { label: "Remove", accessibilityLabel: "Remove file", onPress: () => {} },
      })),
      primary: { label: "Send", onPress: () => {} },
      secondary: { label: "Add More", onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "preparing",
    {
      title: "Send to Studio",
      stateLine: "Preparing clip.mov…",
      guidance: [],
      items: [{ id: "0", name: "clip.mov", detail: "Preparing" }],
      primary: { label: "Cancel", quiet: true, onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "sending",
    {
      title: "Send to Studio",
      stateLine: "Sending 1 of 4 · clip.mov · 48%",
      guidance: ["Keep AppShare open."],
      progress: { label: "clip.mov", percent: 48 },
      items: [
        { id: "0", name: "clip.mov", detail: "480 KB of 1 MB" },
        { id: "1", name: "Family 🧑‍🧑‍🧒‍🧒.heic", detail: "Waiting" },
        { id: "2", name: "IMG_5002.heic", detail: "Waiting" },
        { id: "3", name: "IMG_5003.heic", detail: "Waiting" },
      ],
      primary: { label: "Stop", quiet: true, onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "done",
    {
      title: "Send to Studio",
      stateLine: "Sent 1 item to Studio.",
      guidance: ["Saved in Downloads/AppShare."],
      items: [{ id: "0", name: "clip.mov", detail: "Saved as clip (2).mov." }],
      primary: { label: "Done", quiet: true, onPress: () => {} },
      secondary: { label: "Send More", onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "partial",
    {
      title: "Send to Studio",
      stateLine: "Sent 3 of 4.",
      guidance: [],
      items: [
        { id: "0", name: "clip.mov", detail: "Sent" },
        { id: "1", name: "Family 🧑‍🧑‍🧒‍🧒.heic", detail: "Sent" },
        { id: "2", name: "IMG_5002.heic", detail: "Sent" },
        { id: "3", name: "Quarterly-research-and-development-notes-December-2026-FINAL-updated-for-review.pdf", detail: "Failed" },
      ],
      primary: { label: "Send Remaining", onPress: () => {} },
      secondary: { label: "Done", quiet: true, onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "failed",
    {
      title: "Send to Studio",
      stateLine: "Studio can't save the files.",
      guidance: [],
      items: [{ id: "0", name: "clip.mov", detail: "Failed", action: { label: "Remove", accessibilityLabel: "Remove clip.mov", onPress: () => {} } }],
      primary: { label: "Done", quiet: true, onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "stopped",
    {
      title: "Send to Studio",
      stateLine: "Stopped. Sent 2 of 4.",
      guidance: [],
      items: [
        { id: "0", name: "clip.mov", detail: "Sent" },
        { id: "1", name: "Family 🧑‍🧑‍🧒‍🧒.heic", detail: "Sent" },
        { id: "2", name: "IMG_5002.heic", detail: "Not sent" },
        { id: "3", name: "IMG_5003.heic", detail: "Not sent" },
      ],
      primary: { label: "Send Remaining", onPress: () => {} },
      secondary: { label: "Done", quiet: true, onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "locked",
    {
      title: "Send to Studio",
      stateLine: "Studio is locked. Unlock it to send files.",
      guidance: [],
      items: [],
      primary: { label: "Back", quiet: true, onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "outdated",
    {
      title: "Send to Studio",
      stateLine: "Update AppShare on Studio to send files.",
      guidance: [],
      items: [],
      primary: { label: "Back", quiet: true, onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
  [
    "unconfirmed",
    {
      title: "Send to Studio",
      stateLine: "Sent 3 of 4 to Studio.",
      guidance: ["Check Studio for clip.mov. Sending again may save a second copy."],
      items: [
        { id: "0", name: "clip.mov", detail: "Not confirmed", action: { label: "Send Again", accessibilityLabel: "Send clip.mov again", onPress: () => {} } },
        { id: "1", name: "Family 🧑‍🧑‍🧒‍🧒.heic", detail: "Sent" },
        { id: "2", name: "IMG_5002.heic", detail: "Sent" },
        { id: "3", name: "IMG_5003.heic", detail: "Sent" },
      ],
      primary: { label: "Done", quiet: true, onPress: () => {} },
      clearance: { top: 0, bottom: 0, left: 0, right: 0 },
    },
  ],
];

it("capture the chooser and the send sheet", async () => {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const data: Record<string, string> = {};
  for (const [size, width, height, insets] of VIEWPORTS) {
    for (const scale of SCALES) {
      const tag = `${size}-${scale === 1 ? "default" : "largest"}`;
      const padding = { ...insets };
      for (const [variant, choices] of [
        ["chooser-1", windows(1)],
        ["chooser-3", windows(3)],
        ["chooser-64", windows(64)],
        ["chooser-long", LONG_WINDOWS],
      ] as [string, WindowChoice[]][]) {
        holdArtwork(choices);
        data[`${tag}-${variant}`] = await capture(
          <MirrorWindowChooser
            state="choices"
            label="Choose a window"
            choosing={false}
            choices={choices}
            artworkOfferId="offer-a"
            disconnecting={false}
            padding={padding}
            width={width}
            fontScale={scale}
            onChoose={() => {}}
            onCancel={() => {}}
            onRestart={() => {}}
            restarting={false}
          />,
        );
      }
      holdArtwork([]);
      data[`${tag}-chooser-pending`] = await capture(
        <MirrorWindowChooser
          state="pending"
          label="Looking for windows…"
          choosing={false}
          choices={null}
          artworkOfferId="offer-a"
          disconnecting={false}
          padding={padding}
          width={width}
          fontScale={scale}
          onChoose={() => {}}
          onCancel={() => {}}
          onRestart={() => {}}
          restarting={false}
        />,
      );
      data[`${tag}-chooser-failed`] = await capture(
        <MirrorWindowChooser
          state="failed"
          label="Can't list windows right now."
          choosing={false}
          choices={[]}
          artworkOfferId="offer-a"
          disconnecting={false}
          padding={padding}
          width={width}
          fontScale={scale}
          onChoose={() => {}}
          onCancel={() => {}}
          onRestart={() => {}}
          restarting={false}
        />,
      );
      for (const [state, props] of sendStates) {
        data[`${tag}-send-${state}`] = await capture(
          <SendFilesView {...props} clearance={{ top: insets.top, bottom: insets.bottom, left: insets.left, right: insets.right }} />,
        );
      }
    }
  }
  writeFileSync(
    OUT + "markup.json",
    JSON.stringify({
      data,
      light: getMobileThemeVariables(DEFAULT_MOBILE_THEME_ID, "light"),
      dark: getMobileThemeVariables(DEFAULT_MOBILE_THEME_ID, "dark"),
    }),
  );
});
