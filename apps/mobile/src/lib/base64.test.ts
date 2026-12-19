/**
 * Base64 byte-size estimation for attachment limits: padding is subtracted from
 * the decoded length, including the empty string and long unpadded payloads.
 */

import { describe, expect, it } from "vite-plus/test";

import { estimateBase64ByteSize } from "./base64";

describe("estimateBase64ByteSize", () => {
  it.each<{ input: string; expected: number }>([
    { input: "", expected: 0 },
    { input: "TQ==", expected: 1 },
    { input: "TWE=", expected: 2 },
    { input: "TWFu", expected: 3 },
    { input: "TWFuTQ==", expected: 4 },
    { input: "TWFuTWE=", expected: 5 },
    { input: "TWFu".repeat(250), expected: 750 },
  ])(
    "returns $expected bytes for a base64 payload of $input.length chars",
    ({ input, expected }) => {
      expect(estimateBase64ByteSize(input)).toBe(expected);
    },
  );
});
