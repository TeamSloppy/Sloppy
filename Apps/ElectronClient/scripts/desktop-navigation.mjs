import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

export async function checkNavigation(page, desktop, api) {
  const button = (name, where = page) => where.getByRole("button", { name, exact: true });
  const more = async () => {
    await page.getByLabel("More sections", { exact: true }).click();
    await page.locator(".desktop-footer-extras").waitFor();
  };
  const nav = async id => { await more(); await page.getByTestId("sidebar-nav-" + id).click(); };
  const content = page.locator(".desktop-page-content");
  await nav("overview");
  await content.locator(".stat-card-value").first().waitFor();
  await nav("actors");
  await button("Delegation Tree", content).click();
  await content.locator(".actors-delegation-panel").waitFor();
  await button("Map", content).click();
  await button("+ New Team", content).click();
  await page.getByPlaceholder("e.g. Delivery Team").fill("Test team");
  await page.keyboard.press("Escape");
  await page.route(api + "/v1/visor/chat", route => route.fulfill({ json: { answer: "Test response" } }));
  await nav("visor");
  await content.getByLabel("Message Visor").fill("Test question");
  await button("Send to Visor", content).click();
  await content.getByText("Test response", { exact: true }).waitFor();
  const entry = { label: "sloppy.autodream", level: "info", timestamp: new Date().toISOString(), message: "Recent test event" };
  await page.route(api + "/v1/logs", route => route.fulfill({ json: { entries: [entry] } }));
  await nav("memory");
  await button("Browse memory", content).click();
  await page.getByRole("combobox", { name: "Memory scope" }).fill("Avery");
  await page.getByRole("option", { name: /Avery/ }).click();
  await page.waitForURL(/\/memory\/memories\/agent\/avery$/);
  const tabs = content.getByRole("navigation", { name: "Memory sections" });
  await button("Dreams", tabs).click();
  await content.getByText(entry.message).waitFor();
  await button("Settings", tabs).click();
  await content.getByText("Memory provider", { exact: true }).first().waitFor();
  await nav("logs");
  await content.getByText(entry.message).waitFor();
  await content.getByPlaceholder("Search logs").fill("no matches");
  await content.getByText("No log entries match current filters.").waitFor();
  console.log("126–132, 135 · Overview, actors, Visor, memory scope, activity and log search passed");

  const root = new URL("../../../Examples/UIPlugins/ServerStatus/", import.meta.url);
  const manifest = JSON.parse(await readFile(new URL("manifest.json", root), "utf8"));
  const assets = await Promise.all(["web/index.html", "web/assets/app.css", "web/assets/app.js"].map(async path =>
    ({ path, base64: (await readFile(new URL(path, root))).toString("base64") })));
  const plugins = api + "/v1/ui-plugins";
  await page.route(plugins, route => route.fulfill({ json: [{ manifest, grants: ["core.health.read"] }] }));
  await page.route(plugins + "/" + manifest.id + "/panel", route => route.fulfill({ json: { entry: manifest.panel.entry, assets } }));
  await page.route(plugins + "/" + manifest.id + "/health*", route => route.fulfill({
    json: { snapshot: { status: "ok", version: "0.1.0", updatedAt: entry.timestamp }, stale: false }
  }));
  await more();
  await button("Plugins").click();
  await button("Open web panel").click();
  await page.frameLocator(".ui-plugins-panel iframe").getByText("Core is online").waitFor();
  await page.keyboard.press("Escape");
  await page.locator(".ui-plugins-panel").waitFor({ state: "hidden" });
  console.log("134 · Opened the reviewed Server Status panel with an isolated Core snapshot");

  await more();
  await button("Tutorial").click();
  const tip = page.locator(".tutorial-coachmark");
  await tip.waitFor();
  assert(await page.locator(".desktop-footer-extras").isHidden());
  for (let i = 1; i <= 9; i++) {
    await tip.getByText(i + " / 9", { exact: true }).waitFor();
    if (i > 1) await page.locator(".tutorial-highlight").waitFor();
    await button(i === 9 ? "Finish" : "Next", tip).click();
  }
  await tip.waitFor({ state: "hidden" });
  let attemptedUpload = false;
  await page.route(api + "/v1/support/issue-report", route => { attemptedUpload = true; return route.abort(); });
  await desktop.evaluate(({ shell }) => { shell.openExternal = async url => { globalThis.testIssueURL = url; }; });
  await more();
  await button("Report an Issue").click();
  const draft = page.getByRole("dialog", { name: "Report an Issue" });
  const github = button("Open GitHub form", draft);
  assert(!await github.isEnabled());
  await draft.getByLabel("Summary").fill("Test issue with & and ?");
  await github.click();
  const opened = new URL(await desktop.evaluate(() => globalThis.testIssueURL));
  assert.equal(opened.origin + opened.pathname, "https://github.com/TeamSloppy/Sloppy/issues/new");
  assert.equal(opened.searchParams.get("summary"), "Test issue with & and ?");
  assert(!opened.searchParams.has("logs") && !opened.href.includes("127.0.0.1"));
  assert.equal(attemptedUpload, false);
  await page.keyboard.press("Escape");
  await draft.waitFor({ state: "hidden" });
  console.log("138–139 · Nine tour steps and editing a local GitHub issue draft without uploading logs passed");
}
