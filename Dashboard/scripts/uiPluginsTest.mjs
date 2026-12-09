import assert from "node:assert/strict";
import { mkdir, readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright";
import { createServer } from "vite";

const html = `<!doctype html><html data-theme="minimal"><meta name="viewport" content="width=device-width, initial-scale=1"><div id="root"></div><script type="module" src="/__ui-plugins-entry.js"></script></html>`;
const entry = `
  import React, { useState } from "react";
  import { createRoot } from "react-dom/client";
  import { UIPluginsPanel } from "/src/features/ui-plugins/UIPluginsPanel.tsx";
  import "/src/styles/index.css";
  window.__SLOPPY_CONFIG__ = { apiBase: window.location.origin };
  function Fixture() {
    const [open, setOpen] = useState(false);
    return React.createElement(React.Fragment, null,
      React.createElement("button", { onClick: () => setOpen(true) }, "Open Plugins"),
      open ? React.createElement(UIPluginsPanel, { onClose: () => setOpen(false) }) : null);
  }
  createRoot(document.getElementById("root")).render(React.createElement(Fixture));
`;
const server = await createServer({
  root: fileURLToPath(new URL("..", import.meta.url)),
  server: { host: "127.0.0.1", port: 0 },
  plugins: [{
    name: "ui-plugins-fixture",
    resolveId(id) { if (id === "/__ui-plugins-entry.js") return id; },
    load(id) { if (id === "/__ui-plugins-entry.js") return entry; },
    configureServer(vite) {
      vite.middlewares.use(async (req, res, next) => {
        if (req.url !== "/__ui-plugins") return next();
        res.setHeader("Content-Type", "text/html");
        res.end(await vite.transformIndexHtml(req.url, html));
      });
    }
  }]
});
const manifest = { id: "team.sloppy.server-status", name: "Server Status", version: "0.1.0", description: "Current Core health", permissions: [
  { capability: "core.health.read", required: true, reason: "Show the current Core status" },
  { capability: "background.schedule", required: false, reason: "Refresh without an open client" },
  { capability: "network.http", required: false, reason: "Not supported by v1" }
] };
const payload = Buffer.from([80, 75, 5, 6, ...Array(18).fill(0)]);
const prefix = "/v1/ui-plugins";
const calls = [];
let installed = null;
let browser;
const output = new URL("../../.build/ui-plugins-dashboard/", import.meta.url);
try {
  await server.listen();
  browser = await chromium.launch({ executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH });
  const page = await browser.newPage({ viewport: { width: 375, height: 900 } });
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.route("**/v1/ui-plugins**", async (route) => {
    const request = route.request();
    const path = new URL(request.url()).pathname;
    const call = { path, method: request.method(), body: request.postData() ? request.postDataJSON() : null };
    calls.push(call);
    let body;
    if (path === prefix && call.method === "GET") body = installed ? [installed] : [];
    else if (path === `${prefix}/preview`) body = { manifest, previewId: "fixture-preview", supportedCapabilities: ["core.health.read", "background.schedule"] };
    else if (path.endsWith("/activate") || call.method === "PATCH") body = installed = { manifest, grants: call.body.grants };
    else if (path.endsWith("/health")) body = { stale: true, snapshot: null };
    else if (path.endsWith("/refresh")) body = { stale: false, snapshot: { status: "running", version: "fixture-version", updatedAt: "2026-12-09T09:00:00Z" } };
    else if (path.endsWith("/package")) body = { archiveBase64: payload.toString("base64") };
    else return route.fulfill({ status: 404, json: { error: "not_found" } });
    await route.fulfill({ json: body });
  });
  await mkdir(output, { recursive: true });
  await page.goto(`http://127.0.0.1:${server.httpServer.address().port}/__ui-plugins`);
  const launcher = page.getByRole("button", { name: "Open Plugins" });
  await launcher.click();
  const dialog = page.getByRole("dialog", { name: "Plugins" });
  await dialog.getByText("No plugins installed.").waitFor();
  await dialog.getByLabel("Import plugin ZIP").setInputFiles({ name: "fixture.sloppy-plugin.zip", mimeType: "application/zip", buffer: payload });
  const review = dialog.getByRole("region", { name: "Review import" });
  const install = review.getByRole("button", { name: "Install with selected permissions" });
  await install.waitFor();
  assert.equal(await install.isDisabled(), true);
  assert.equal(await review.getByRole("checkbox", { name: /Run scheduled Core refresh/ }).isChecked(), false);
  assert.equal(await review.getByRole("checkbox", { name: /network\.http/ }).isDisabled(), true);
  assert.equal(calls.find((call) => call.path.endsWith("/preview")).body.archiveBase64, payload.toString("base64"));
  assert.equal(calls.filter((call) => call.path.endsWith("/activate")).length, 0);
  assert.equal(await dialog.locator("iframe").count(), 0);
  assert.equal(await dialog.evaluate((element) => element.scrollWidth > element.clientWidth + 1), false);
  await page.screenshot({ path: fileURLToPath(new URL("import-375.png", output)) });
  await review.getByRole("checkbox", { name: /Read Core health/ }).check();
  await install.click();
  await dialog.getByText("Server Status installed.").waitFor();
  assert.deepEqual(calls.find((call) => call.path.endsWith("/activate")).body, { previewId: "fixture-preview", grants: ["core.health.read"] });
  const record = dialog.getByRole("article", { name: "Server Status" });
  const schedule = record.getByRole("checkbox", { name: /Run scheduled Core refresh/ });
  await schedule.click();
  await record.getByText("Background refresh enabled on Core.").waitFor();
  await schedule.click();
  await dialog.getByText("Permissions updated for Server Status.").waitFor();
  assert.deepEqual(calls.filter((call) => call.method === "PATCH").map((call) => call.body.grants), [["core.health.read", "background.schedule"], ["core.health.read"]]);
  await record.getByRole("button", { name: "Read Core snapshot" }).click();
  await record.getByText("No Core snapshot yet.").waitFor();
  await record.getByRole("button", { name: "Refresh now" }).click();
  await record.getByText(/Core is online.*fixture-version/).waitFor();
  assert.equal(await dialog.locator("iframe").count(), 0);
  const download = page.waitForEvent("download");
  await record.getByRole("button", { name: "Export ZIP" }).click();
  const archive = await download;
  assert.equal(archive.suggestedFilename(), "team.sloppy.server-status-0.1.0.sloppy-plugin.zip");
  assert.deepEqual(await readFile(await archive.path()), payload);
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.screenshot({ path: fileURLToPath(new URL("installed-1440.png", output)) });
  await page.keyboard.press("Escape");
  await dialog.waitFor({ state: "hidden" });
  assert.equal(await launcher.evaluate((element) => element === document.activeElement), true);
  assert.deepEqual(errors, []);
  console.log("PASS: Dashboard UI plugin consent, installed grants, ZIP export, responsive layout and keyboard dismissal (mock Core).");
} finally {
  await browser?.close();
  await server.close();
}
