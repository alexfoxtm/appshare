import { describe, expect, it, vi } from "vite-plus/test";

import { DEFAULT_TERMINAL_ID, type ProjectScript } from "@t3tools/contracts";

import { getTerminalLabel } from "@t3tools/shared/terminalLabels";

import type { AppBarMenuItem } from "../../components/ui/AppBar.types";
import { menuActionsFromAppBarItems } from "../../components/ui/menuActionItems";
import {
  buildTerminalOptionsMenu,
  buildThreadTerminalMenu,
  nextOpenTerminalId,
  previousLiveTerminalId,
  terminalCloseMenuItem,
  type TerminalMenuSession,
} from "./terminalMenu";

const harness = vi.hoisted(() => ({
  platform: "ios" as "ios" | "android",
}));

// The options menu must not branch on the device. If it ever imports Platform,
// this mock makes the difference visible to the parity test below.
vi.mock("react-native", () => ({
  Platform: {
    get OS() {
      return harness.platform;
    },
  },
}));

function makeMenuSession(input: {
  readonly terminalId: string;
  readonly status: TerminalMenuSession["status"];
}): TerminalMenuSession {
  return {
    terminalId: input.terminalId,
    cwd: null,
    status: input.status,
    hasRunningSubprocess: false,
    displayLabel: getTerminalLabel(input.terminalId),
    updatedAt: null,
  };
}

describe("nextOpenTerminalId", () => {
  it("avoids the mounted primary tab when the session list is still empty", () => {
    expect(
      nextOpenTerminalId({
        listedTerminalIds: [],
        activeRouteTerminalId: DEFAULT_TERMINAL_ID,
      }),
    ).toBe("term-2");
  });
});

describe("previousLiveTerminalId", () => {
  it("prefers the nearest live session below the exited id", () => {
    expect(
      previousLiveTerminalId({
        sessions: [
          makeMenuSession({ terminalId: DEFAULT_TERMINAL_ID, status: "running" }),
          makeMenuSession({ terminalId: "term-2", status: "running" }),
          makeMenuSession({ terminalId: "term-3", status: "exited" }),
          makeMenuSession({ terminalId: "term-4", status: "running" }),
        ],
        exitedTerminalId: "term-3",
      }),
    ).toBe("term-2");
  });
});

describe("terminalCloseMenuItem", () => {
  it("is offered on every device, since the menu is the only close action", () => {
    const onPress = () => {};
    const item = terminalCloseMenuItem({ canOperate: true, onPress });
    expect(item).toMatchObject({ id: "terminal-close", title: "Close terminal", icon: "trash" });
  });

  it("is destructive and follows the operate permission", () => {
    const denied = terminalCloseMenuItem({ canOperate: false, onPress: () => {} });
    if ("items" in denied) throw new Error("expected an action item");
    expect(denied.destructive).toBe(true);
    expect(denied.disabled).toBe(true);
    const allowed = terminalCloseMenuItem({ canOperate: true, onPress: () => {} });
    if ("items" in allowed) throw new Error("expected an action item");
    expect(allowed.disabled).toBe(false);
  });

  it("runs the close handler", () => {
    let closes = 0;
    const item = terminalCloseMenuItem({
      canOperate: true,
      onPress: () => {
        closes += 1;
      },
    });
    if ("items" in item) throw new Error("expected an action item");
    item.onPress();
    expect(closes).toBe(1);
  });
});

describe("buildTerminalOptionsMenu", () => {
  const fontMenu: AppBarMenuItem = {
    id: "text-size",
    title: "Text size",
    icon: "textformat.size",
    inline: true,
    items: [
      { id: "font-decrease", title: "A- 11.0 pt", onPress: () => {} },
      { id: "font-increase", title: "A+ 13.0 pt", onPress: () => {} },
    ],
  };

  const build = () =>
    buildTerminalOptionsMenu({
      canOperate: true,
      fontMenu,
      sessions: [
        makeMenuSession({ terminalId: DEFAULT_TERMINAL_ID, status: "running" }),
        makeMenuSession({ terminalId: "term-2", status: "exited" }),
      ],
      terminalId: DEFAULT_TERMINAL_ID,
      workspaceRoot: "/Users/alex/appshare",
      status: { status: "running", hasRunningSubprocess: false },
      onSelectTerminal: () => {},
      onOpenNewTerminal: () => {},
      onCloseTerminal: () => {},
    });

  const summary = (menu: ReturnType<typeof build>) => ({
    title: menu.title,
    status: menu.status,
    actions: menuActionsFromAppBarItems(menu.items).map((action) => ({
      id: action.id,
      title: action.title,
    })),
  });

  it("offers the same items, labels and order on iOS and Android", () => {
    harness.platform = "ios";
    const ios = summary(build());
    harness.platform = "android";
    const android = summary(build());
    try {
      expect(android).toEqual(ios);
      expect(ios.title).toBe("Terminal options");
      expect(ios.actions.map((action) => action.id)).toEqual([
        "text-size",
        `terminal-session:${DEFAULT_TERMINAL_ID}`,
        "terminal-session:term-2",
        "terminal-new",
        "terminal-close",
      ]);
      expect(ios.actions.at(-1)?.title).toBe("Close terminal");
    } finally {
      harness.platform = "ios";
    }
  });
});

describe("buildThreadTerminalMenu", () => {
  const scripts: ReadonlyArray<ProjectScript> = [
    {
      id: "setup",
      name: "Setup Worktree",
      command: "bash scripts/t3-setup.sh",
      icon: "configure",
      runOnWorktreeCreate: true,
    },
    {
      id: "archive",
      name: "Archive Worktree",
      command: "bash scripts/t3-archive.sh",
      icon: "configure",
      runOnWorktreeCreate: false,
      runOnSettle: true,
    },
  ];

  it("places terminal sessions and Open new terminal before project scripts", () => {
    const menu = buildThreadTerminalMenu({
      canOpenTerminal: true,
      canOperateTerminal: true,
      projectScripts: scripts,
      terminalSessions: [makeMenuSession({ terminalId: DEFAULT_TERMINAL_ID, status: "running" })],
      onOpenTerminal: () => {},
      onOpenNewTerminal: () => {},
      onRunProjectScript: async () => {},
    });

    expect(menu).not.toBeNull();
    expect(menu!.items.map((section) => section.id)).toEqual(["terminals", "scripts"]);
    expect(menuActionsFromAppBarItems(menu!.items).map((action) => action.id)).toEqual([
      `terminal-${DEFAULT_TERMINAL_ID}`,
      "terminal-new",
      "script-setup",
      "script-archive",
    ]);
  });

  it("places Open new terminal before the empty project scripts placeholder", () => {
    const menu = buildThreadTerminalMenu({
      canOpenTerminal: true,
      canOperateTerminal: true,
      projectScripts: [],
      terminalSessions: [],
      onOpenTerminal: () => {},
      onOpenNewTerminal: () => {},
      onRunProjectScript: async () => {},
    });

    expect(menu).not.toBeNull();
    expect(menuActionsFromAppBarItems(menu!.items).map((action) => action.id)).toEqual([
      "terminal-new",
      "script-none",
    ]);
  });
});
