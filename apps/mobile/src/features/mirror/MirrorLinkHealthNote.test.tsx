// @vitest-environment jsdom

/**
 * The health note's UI: nothing without a live picture, one compact line per
 * state, and the measured numbers exactly as the model names them.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

vi.mock("react-native", () => ({
  View: ({ children, className }: { children?: ReactNode; className?: string }) => (
    <div className={className}>{children}</div>
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityLiveRegion,
  }: {
    children: ReactNode;
    accessibilityLiveRegion?: "off" | "polite" | "assertive";
  }) => <span aria-live={accessibilityLiveRegion}>{children}</span>,
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children }: { children: ReactNode }) => <div data-glass="">{children}</div>,
}));

import type { HostSettings, ShareState } from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorLinkHealthNote } from "./MirrorLinkHealthNote";
import type { MirrorLinkFacts } from "./mirrorLinkHealth";

const connected = {
  phase: "connected",
  macId: "mac-a",
  macName: "Studio",
  route: "network",
} as const;
const sharing: ShareState = {
  phase: "sharing",
  target: "screen",
  picture: { width: 1512, height: 982 },
};
const settings: HostSettings = {
  supported: true,
  bitrate: 15_000_000,
  maxFPS: 60,
  captureScale: 2,
  stream: { width: 1512, height: 982, fps: 60, mbps: 15 },
  away: null,
  pinnedBitrate: null,
  pendingBitrate: null,
  presets: [15_000_000],
  pinnedMaxFPS: null,
  pinnedCaptureScale: null,
  pendingMaxFPS: null,
  pendingCaptureScale: null,
  maxFPSChoices: [60],
  captureScaleChoices: [2],
};
const base: MirrorLinkFacts = { connection: connected, share: sharing, settings };

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  return {
    text: () => container.textContent,
    async render(facts: MirrorLinkFacts) {
      await act(async () => root.render(<MirrorLinkHealthNote facts={facts} />));
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

it("draws nothing without a live picture", async () => {
  const ui = setup();
  try {
    await ui.render({ ...base, connection: null });
    expect(ui.text()).toBe("");
    await ui.render({ ...base, share: { phase: "starting", target: "screen" } });
    expect(ui.text()).toBe("");
  } finally {
    await ui.dispose();
  }
});

it("draws each health state as one compact measured line", async () => {
  const ui = setup();
  try {
    await ui.render({ ...base, rttMs: 24 });
    expect(ui.text()).toBe("Link good · 60 fps · RTT 24 ms");

    await ui.render({ ...base, rttMs: 150 });
    expect(ui.text()).toBe("Link slow · 60 fps · RTT 150 ms");

    await ui.render({ ...base, rttMs: 300 });
    expect(ui.text()).toBe("Link poor · 60 fps · RTT 300 ms");

    await ui.render({ ...base, stalledMs: 2_500 });
    expect(ui.text()).toBe("Link stalled · no frame for 2.5 s · 60 fps");

    await ui.render({ ...base, settings: null });
    expect(ui.text()).toBe("Link quality unknown");
  } finally {
    await ui.dispose();
  }
});
