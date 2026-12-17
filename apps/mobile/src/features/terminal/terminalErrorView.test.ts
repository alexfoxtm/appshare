import { expect, it } from "vite-plus/test";

import { resolveTerminalErrorView } from "./terminalErrorView";

it("keeps a failed command's session and shows its reason", () => {
  expect(
    resolveTerminalErrorView({
      error: "The shell exited unexpectedly.",
      canOperate: true,
      status: "error",
      hasSession: true,
    }),
  ).toEqual({ kind: "notice", reason: "The shell exited unexpectedly." });
});

it("keeps a session a viewer can only read", () => {
  expect(
    resolveTerminalErrorView({
      error: "Terminal disconnected.",
      canOperate: false,
      status: "running",
      hasSession: true,
    }),
  ).toEqual({ kind: "notice", reason: "Terminal disconnected." });
});

it("shows the reason alone when no session was ever drawn", () => {
  expect(
    resolveTerminalErrorView({
      error: "Terminal disconnected.",
      canOperate: true,
      status: "error",
      hasSession: false,
    }),
  ).toEqual({ kind: "replace", reason: "Terminal disconnected." });
});

it("leaves a live terminal alone when the error is not its own", () => {
  expect(
    resolveTerminalErrorView({
      error: "A write was refused.",
      canOperate: true,
      status: "running",
      hasSession: true,
    }),
  ).toEqual({ kind: "none" });
  expect(
    resolveTerminalErrorView({
      error: null,
      canOperate: true,
      status: "error",
      hasSession: true,
    }),
  ).toEqual({ kind: "none" });
});
