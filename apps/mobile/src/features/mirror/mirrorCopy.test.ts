import { describe, expect, it } from "vitest";

import { describeCloseReason } from "./mirrorCopy.ts";

describe("locked host close copy", () => {
  it("keeps the Mac's explicit lock reason", () => {
    expect(describeCloseReason("macLocked")).toBe("The Mac is locked.");
    expect(describeCloseReason("macSessionUnavailable")).toBe("Another user is on screen");
  });

  it("keeps every other close generic", () => {
    expect(describeCloseReason("refused")).toBe("The mirror connection closed.");
    expect(describeCloseReason("notAReason")).toBe("The connection closed.");
  });
});
