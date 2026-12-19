/**
 * The Files modal presents with its header. A modal gets its navigation bar
 * when it is presented, so the bar cannot be added afterwards by AppBar.
 */

import { expect, test } from "vite-plus/test";

import { FILES_ROUTE_OPTIONS } from "./filesRouteOptions";

test("the Files modal is presented with its header", () => {
  expect(FILES_ROUTE_OPTIONS).toMatchObject({
    presentation: "modal",
    headerShown: true,
  });
});
