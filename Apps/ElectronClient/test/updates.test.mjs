import { test } from "node:test";
import assert from "node:assert/strict";
import { desktopUpdate } from "../src/updates.mjs";

const release = (tag_name, name, extra = {}) => ({ tag_name, assets: [{ name }], ...extra });
test("client check excludes Core, Native, prereleases and other builds", async () => {
  const name = "Sloppy-Electron-darwin-arm64.zip";
  const entries = [release("v5.0.0", "Sloppy.dmg"), release("v4.0.0", "Sloppy-Electron-linux-arm64.zip"),
    release("v3.0.0", "Sloppy-Electron-darwin-x64.zip"), release("v2.0.0", name, { draft: true }),
    release("v1.3.0", name, { prerelease: true }), release("v1.0.0-beta.1", name)];
  const check = () => desktopUpdate("0.9.0", async (url, options) => {
    assert.equal(new URL(url).pathname, "/repos/TeamSloppy/Sloppy/releases");
    assert.equal(options.credentials, "omit");
    return Response.json(entries);
  }, "darwin", "arm64");
  assert.deepEqual(await check(), { current: "0.9.0", latest: null, available: false });
  entries.push(release("v0.9.0", name));
  assert.equal((await check()).available, false);
  entries.push(release("v0.10.0", name));
  assert.deepEqual(await check(), { current: "0.9.0", latest: "0.10.0", available: true });
  await assert.rejects(() => desktopUpdate("0.9.0", async () => new Response(null, { status: 503 })));
});
