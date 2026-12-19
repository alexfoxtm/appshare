import { expect, it } from "vite-plus/test";

import { estimateBase64ByteSize } from "./base64";

it.each([
  { name: "empty", input: "", bytes: 0 },
  { name: "one byte, two padding marks", input: "TQ==", bytes: 1 },
  { name: "two bytes, one padding mark", input: "TWE=", bytes: 2 },
  { name: "three bytes, no padding", input: "TWFu", bytes: 3 },
  { name: "four bytes, two padding marks", input: "TWFuTQ==", bytes: 4 },
  { name: "five bytes, one padding mark", input: "TWFuTWE=", bytes: 5 },
  { name: "1000 unpadded chars", input: "TWFu".repeat(250), bytes: 750 },
])("estimates $bytes bytes for $name", ({ input, bytes }) => {
  expect(estimateBase64ByteSize(input)).toBe(bytes);
});
