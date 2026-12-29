import assert from "node:assert/strict";
import { resolve, join } from "node:path";
import { test } from "node:test";
import { assetPath } from "../src/content.mjs";

const root = resolve("dashboard");

test("serves SPA routes and static assets without sending an asset fallback", () => {
  assert.equal(assetPath(root, "/projects/demo/tasks", true), join(root, "index.html"));
  assert.equal(assetPath(root, "/assets/main.js", true), join(root, "assets", "main.js"));
  assert.equal(assetPath(root, "/fonts/missing", true), join(root, "fonts", "missing"));
  assert.equal(assetPath(root, "/", false), join(root, "index.html"));
});

test("rejects ambiguous or escaping resource paths", () => {
  for (const input of ["/%2e%2e/config.json", "/assets%2f..%2fmain.js", "/%5csecret", "/%00", "/%zz"]) {
    assert.equal(assetPath(root, input, true), null, input);
  }
});
