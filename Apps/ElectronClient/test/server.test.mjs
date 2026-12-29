import assert from "node:assert/strict";
import { test } from "node:test";
import { checkServer, dashboardHost, normalizeServer } from "../src/server.mjs";

test("normalizes local and HTTPS Core addresses", () => {
  assert.equal(normalizeServer(" 127.0.0.1:25101 "), "http://127.0.0.1:25101");
  assert.equal(normalizeServer("http://[::1]:25101"), "http://[::1]:25101");
  assert.equal(normalizeServer("https://Sloppy.Example:443/"), "https://sloppy.example");
});

test("rejects ambiguous addresses, non-HTTP schemes, and cleartext remote Core", () => {
  for (const url of [
    "", "example.test", "file:///tmp/workspace", "https://op:secret@sloppy.example",
    "https://sloppy.example/v1", "https://sloppy.example/?next=/", "https://sloppy.example/#fragment"
  ]) {
    assert.throws(() => normalizeServer(url), Error, url);
  }
});

test("assigns each backend a stable, separate renderer origin", () => {
  const first = normalizeServer("http://localhost:25101");
  assert.match(dashboardHost(first), /^[0-9a-f]{32}\.localhost$/);
  assert.equal(dashboardHost(first), dashboardHost(normalizeServer("localhost:25101")));
  assert.notEqual(dashboardHost(first), dashboardHost("http://localhost:25102"));
});

test("checks the Core health endpoint without following a redirect", async () => {
  const server = "http://127.0.0.1:25101";
  await checkServer(server, async (url, options) => {
    assert.equal(url, `${server}/health`);
    assert.equal(options.redirect, "error");
    assert.ok(options.signal instanceof AbortSignal);
    return Response.json({ status: "ok", pid: 42 });
  });
  await assert.rejects(checkServer(server, async () => new Response("<html></html>")), /Core health response/);
  await assert.rejects(checkServer(server, async () => { throw new Error("offline"); }), /Could not reach/);
});
