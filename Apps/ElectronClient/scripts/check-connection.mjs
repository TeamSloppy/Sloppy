import assert from "node:assert/strict";
import { createServer } from "node:http";
import { mkdir, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import electronBinary from "electron";
import { _electron as electron } from "../../../Dashboard/node_modules/playwright/index.mjs";

const appRoot = fileURLToPath(new URL("../", import.meta.url));
const profile = await mkdtemp(join(tmpdir(), "sloppy-connection-test-"));
const output = process.env.SLOPPY_SCREENSHOTS;
const executablePath = process.env.SLOPPY_TEST_EXECUTABLE;
let offline = false;
const server = createServer((request, response) => {
  const path = new URL(request.url, "http://localhost").pathname;
  if (offline && path.startsWith("/v1/")) {
    setTimeout(() => {
      response.writeHead(503, { "access-control-allow-origin": "*" });
      response.end();
    }, 350);
    return;
  }
  if (path === "/demo" || path === "/second") {
    response.writeHead(200, { "content-type": "text/html" });
    response.end("<title>Sample " + path + "</title><style>body{background:#e8e5de;color:#28231f;font:16px/1.5 system-ui;padding:9%}h1{font-size:clamp(34px,6vw,80px);line-height:1;letter-spacing:-.05em}h2{font-size:13px;border-bottom:1px solid;padding-bottom:22px}a{color:inherit}</style><h2>PRODUCT LAUNCH · DEMO</h2>" +
      (path === "/demo" ? "<h1>Release notes</h1><p>Review the desktop experience from setup to the first message.</p><a href='/second'>View checklist →</a>" :
        "<h1>Checklist</h1><ol><li>Verify sign-in</li><li>Create a project</li><li>Review the changes</li></ol><a href='/demo'>Release notes →</a>"));
    return;
  }
  response.writeHead(200, { "content-type": "application/json", "access-control-allow-origin": "*",
    "access-control-allow-methods": "GET,OPTIONS,POST", "access-control-allow-headers": "*" });
  const result = path === "/health" ? { status: "ok", pid: 321 }
    : path === "/v1/config" ? { onboarding: { completed: true }, ui: {}, models: [] }
    : path === "/v1/updates/check" ? { currentVersion: "1.0.0", latestVersion: "1.1.0", isReleaseBuild: true,
        updateAvailable: request.method === "POST", updateKind: "release", deploymentKind: "local" }
    : path.endsWith("/chat-approval-default") ? { mode: "ask_for_approval" }
    : path === "/v1/agents" ? [{ id: "avery", displayName: "Avery" }] : [];
  response.end(JSON.stringify(result));
});
await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
const api = "http://127.0.0.1:" + server.address().port;
const desktop = await electron.launch({
  executablePath: executablePath || electronBinary, cwd: appRoot, timeout: 20000,
  args: [...(executablePath ? [] : [appRoot]), "--user-data-dir=" + profile]
});
const errors = [];
desktop.on("window", page => {
  page.setDefaultTimeout(9000);
  page.on("pageerror", error => errors.push(error.message));
});

async function shot(page, name) {
  if (!output) return;
  await mkdir(output, { recursive: true });
  await page.evaluate(() => document.fonts.ready);
  await page.mouse.move(2, 2);
  await page.screenshot({ path: join(output, name + ".png"), scale: "css", animations: "disabled" });
}

async function setupConsole() {
  await desktop.evaluate(({ net, shell, safeStorage }) => {
    const real = net.fetch.bind(net);
    const storedFixtures = new Map();
    safeStorage.isAsyncEncryptionAvailable = async () => true;
    safeStorage.encryptStringAsync = async (value) => {
      const key = `protected fixture ${storedFixtures.size}`;
      storedFixtures.set(key, value);
      return Buffer.from(key);
    };
    safeStorage.decryptStringAsync = async (buffer) => {
      const result = storedFixtures.get(buffer.toString());
      if (result === undefined) throw new Error("Unrecognized secure storage fixture.");
      return { result, isTemporarilyUnavailable: false, shouldReEncrypt: false };
    };
    const mock = globalThis.consoleTest = { opens: [], flows: 0, polls: 0, empty: false, approved: false };
    const instanceID = "09F1538E-516C-4F47-B0DA-60BDFEB6C572";
    const hostID = "71253C0A-5341-46C7-BC90-B4E98ECB6CD7";
    const owner = "6CE9611A-432D-46A8-A3A4-89BA5FB8410E";
    const fingerprint = async value => Buffer.from(await crypto.subtle.digest("SHA-256", Buffer.from(value, "base64"))).toString("hex");
    const certificateDER = Buffer.from("test host").toString("base64");
    shell.openExternal = async url => mock.opens.push(url);
    net.fetch = async (url, options) => {
      const parsed = new URL(url);
      if (parsed.origin === "https://api.github.com") {
        if (mock.releaseError) return new Response(null, { status: 503 });
        const name = "Sloppy-Electron-" + process.platform + "-" + process.arch + ".zip";
        const assets = mock.published ? [{ name }] : [{ name: "sloppy-core.zip" }];
        return Response.json([{ tag_name: "v1.2.3", assets }]);
      }
      if (parsed.origin !== "https://console.sloppy.team") return real(url, options);
      if (parsed.pathname === "/v1/auth/device/start") {
        mock.flows++;
        return Response.json({ flowID: "private-flow", userCode: "DEMO-2026",
          verificationURL: "https://auth.sloppy.team/device", interval: 5, expiresIn: mock.flows === 2 ? 1 : 120 });
      }
      if (parsed.pathname === "/v1/auth/device/poll") {
        if (++mock.polls === 1) return Response.json({ status: "pending" }, { status: 202 });
        return Response.json({ accessToken: "test-access", refreshToken: "test-refresh", expiresIn: 3600 });
      }
      if (parsed.pathname === "/v1/devices") {
        mock.device = JSON.parse(options.body);
        return Response.json(mock.device);
      }
      if (parsed.pathname === "/v1/me") {
        if (options.headers.authorization !== "Bearer test-access") return new Response(null, { status: 401 });
        return Response.json({
          account: { id: owner, personalSpaceID: "personal", name: "Demo", email: "demo@example.test" },
          organizations: [{ id: "team", name: "Example Team" }],
          onlineDeviceIDs: [hostID],
          devices: [{ id: hostID, name: "Demo Mac", accountID: owner, status: "active", certificateDER },
            ...(mock.device ? [{ ...mock.device, status: mock.approved ? "active" : "pending" }] : [])],
          grants: mock.approved && mock.device ? [{ deviceID: mock.device.id, signingPublicKey: mock.device.signingPublicKey,
            accountID: owner, instanceID, status: "active", certificateFingerprint: await fingerprint(mock.device.certificateDER),
            permissions: ["read", "write", "run_agents"] }] : [],
          instances: mock.empty ? [] : [
            { id: instanceID, name: "Personal Core", spaceID: "personal", hostDeviceID: hostID, status: "active",
              hostCertificateFingerprint: await fingerprint(certificateDER) },
            { id: "shared", name: "Build Core", spaceID: "team", status: "active" },
            { id: "next", name: "Lab Core", spaceID: "team", status: "pending" },
            { id: "retired", name: "Retired Core", spaceID: "team", status: "revoked" }
          ]
        });
      }
      if (parsed.pathname === "/v1/auth/logout") return new Response(null, { status: 204 });
      throw new Error("Unexpected route");
    };
  });
}

async function checkBrowser(start) {
  await start.getByRole("heading", { name: "Open your workspace" }).waitFor();
  const direct = start.getByRole("button", { name: /Connect directly/ });
  const win = await desktop.browserWindow(start);
  await start.emulateMedia({ reducedMotion: "reduce" });
  await win.evaluate(window => window.setContentSize(375, 640));
  await start.waitForFunction(() => window.innerWidth < 400);
  assert.equal(await start.locator("#welcome-field").isVisible(), false);
  assert(await start.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await shot(start, "welcome-narrow");
  await direct.click();
  await start.getByLabel("Server address").waitFor();
  await start.getByRole("button", { name: /Back/ }).click();
  await direct.click();
  await start.keyboard.press("Escape");
  assert(await direct.evaluate(button => document.activeElement === button));
  await win.evaluate(window => window.setSize(1360, 880));
  await start.emulateMedia({ reducedMotion: "no-preference" });
  await start.locator("#welcome-field").waitFor();
  assert.equal(await start.evaluate(() => getComputedStyle(document.documentElement).backgroundColor), "rgb(25, 25, 25)");
  await shot(start, "13-welcome");
  const ready = desktop.waitForEvent("window");
  await start.getByRole("button", { name: /Use as a browser/ }).click();
  const page = await ready;
  await page.getByText("Where to next?").waitFor();
  await shot(page, "83-home");
  const input = page.getByLabel("Web search");
  await input.fill(api + "/demo");
  await input.press("Enter");
  await page.getByRole("button", { name: "Sample /demo" }).first().waitFor();
  const protectedPage = await desktop.evaluate(async ({ webContents }) => {
    const tab = webContents.getAllWebContents().find(entry => entry.getURL().endsWith("/demo"));
    if (!tab) return false;
    return tab.executeJavaScript("!window.sloppyConnection && !window.sloppyBrowser && !window.sloppyDesktop && !window.require");
  });
  assert(protectedPage);
  await page.getByRole("button", { name: "Pin current page" }).click();
  const address = page.getByLabel("Address", { exact: true });
  await address.fill(api + "/second");
  await address.press("Enter");
  await page.getByRole("button", { name: "Sample /second" }).first().waitFor();
  await page.getByRole("button", { name: "Back", exact: true }).click();
  await page.getByRole("button", { name: "Forward", exact: true }).click();
  await page.getByRole("button", { name: "New tab", exact: true }).click();
  await page.getByText("Where to next?").waitFor();
  await input.fill(api + "/demo");
  await input.press("Enter");
  await page.locator("#tabs .row.active").getByRole("button", { name: "Sample /demo", exact: true }).waitFor();
  await page.getByLabel("Split view").click();
  assert.equal(await page.getByLabel("Split view").getAttribute("aria-pressed"), "true");
  const views = await desktop.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()
    .find(w => w.webContents.getURL().startsWith("sloppy-desktop://browser/")).contentView.children.map(view => view.getBounds()));
  assert.equal(views.length, 2);
  assert.notEqual(views[0].x, views[1].x);
  await page.getByLabel("Split view").click();
  await page.getByLabel("Site settings").click();
  await page.getByLabel("Page zoom").press("ArrowRight");
  await page.getByText("110%").waitFor();
  await shot(page, "89-site");
  await page.keyboard.press("Escape");
  await page.getByLabel("Annotate page").click();
  const canvas = page.locator("#page-image");
  await canvas.waitFor();
  const bounds = await canvas.boundingBox();
  await page.mouse.move(bounds.x + 95, bounds.y + 210);
  await page.mouse.down();
  await page.mouse.move(bounds.x + 260, bounds.y + 210, { steps: 10 });
  await page.mouse.up();
  await shot(page, "84-annotate");
  await page.getByRole("button", { name: "Save to notes" }).click();
  await page.locator("#note-list img").waitFor();
  await page.getByLabel("Note", { exact: true }).fill("Check the first-run experience.");
  await page.getByRole("button", { name: "Save note", exact: true }).click();
  await page.locator("#note-list").getByText("Check the first-run experience.").waitFor();
  await shot(page, "86-notes");
  await page.getByLabel("Tasks", { exact: true }).click();
  await page.getByLabel("New task").fill("Review the release notes");
  await page.getByRole("button", { name: "Add", exact: true }).click();
  await page.getByRole("checkbox", { name: "Review the release notes" }).check();
  await shot(page, "87-tasks");
  await page.getByLabel("Time & Focus").click();
  await page.locator("#durations").getByText(/127.0.0.1/).first().waitFor();
  await shot(page, "88-time");
  await page.getByRole("button", { name: "History" }).click();
  await page.locator("#visits").getByRole("button", { name: "Sample /demo", exact: true }).first().waitFor();
  await shot(page, "85-history");
  await page.getByRole("button", { name: "Favorites", exact: true }).click();
  await page.locator("#bookmarks").getByText("Sample /demo", { exact: true }).waitFor();
  await shot(page, "85-favorites");
  await page.getByRole("button", { name: "Downloads", exact: true }).click();
  await page.getByText("No downloads in this session.").waitFor();
  await shot(page, "85-downloads");
  await page.getByRole("button", { name: "Extensions", exact: true }).click();
  await page.getByRole("button", { name: "Add extension…" }).waitFor();
  await shot(page, "89-extensions");
  await page.getByRole("button", { name: "Home", exact: true }).click();
  await page.getByRole("button", { name: "Work", exact: true }).click();
  console.log("13 · Neutral welcome, isolated browser and return to Work passed");
  return page;
}

async function checkConsole(start) {
  const connect = start.getByRole("button", { name: /Connect to Sloppy/ });
  await connect.click();
  await start.locator("#console-back").click();
  await connect.click();
  const signIn = start.getByRole("button", { name: "Sign in to Console" });
  await signIn.waitFor();
  await shot(start, "14-console");
  await signIn.click();
  await start.getByRole("button", { name: "Cancel sign-in" }).click();
  await signIn.click();
  await start.getByText(/sign-in code expired/).waitFor();
  await shot(start, "15-expired");
  await signIn.click();
  await start.getByText("DEMO-2026", { exact: true }).waitFor();
  await shot(start, "15-code");
  await start.getByRole("button", { name: "Open sign-in page" }).click();
  assert.deepEqual(await desktop.evaluate(() => globalThis.consoleTest.opens), ["https://auth.sloppy.team/device"]);
  await start.getByText("Build Core", { exact: true }).waitFor({ timeout: 17000 });
  assert.equal(await start.getByRole("listitem").count(), 4);
  const items = await start.locator("#console-instances").innerText();
  for (const word of ["Personal", "Example Team", "Active", "Pending", "Revoked"]) assert(items.includes(word));
  assert(!JSON.stringify(await start.evaluate(() => window.sloppyConnection.refreshConsole())).includes("test-access"));
  await shot(start, "16-instances");
  if (process.platform !== "win32") {
    await start.getByRole("button", { name: "Connect to Personal Core" }).click();
    const dialog = start.getByRole("dialog");
    await dialog.getByRole("button", { name: "Request access", exact: true }).waitFor();
    await shot(start, "17-device");
    await dialog.getByRole("button", { name: "Request access", exact: true }).click();
    await dialog.getByText(/Waiting for device approval/).waitFor();
    await shot(start, "17-pending");
    await desktop.evaluate(() => { globalThis.consoleTest.approved = true; });
    await dialog.getByRole("button", { name: "Refresh" }).click();
    await dialog.getByLabel("Server fingerprint or connection link").fill("0".repeat(64));
    await dialog.getByRole("button", { name: "Connect", exact: true }).click();
    await dialog.getByText(/does not match this server/).waitFor();
    await shot(start, "17-mismatch");
    await dialog.getByRole("button", { name: "Cancel" }).click();
    await dialog.waitFor({ state: "hidden" });
    console.log("17 · Local device, approval and declining an untrusted fingerprint passed");
  }
  await desktop.evaluate(() => { globalThis.consoleTest.empty = true; });
  await start.getByRole("button", { name: "Refresh" }).click();
  await start.getByText("No instances are linked to this account yet.").waitFor();
  await shot(start, "16-no-instances");
  await desktop.evaluate(() => { globalThis.consoleTest.empty = false; });
  await start.getByRole("button", { name: /Connect to a self-hosted server/ }).click();
  console.log("14–16 · Console device sign-in, cancellation, expiration, directory, refresh and empty state passed");
}

async function checkSelfHosted(start, browser) {
  const address = start.getByLabel("Server address");
  await address.waitFor();
  await shot(start, "18-address");
  if (process.platform === "darwin") {
    await start.getByRole("button", { name: /Set up a local backend/ }).click();
    const install = start.getByRole("button", { name: "Install Sloppy" });
    await install.waitFor();
    await shot(start, "20-install");
    // Test the UI against installer events without downloading or installing software.
    await desktop.evaluate(({ ipcMain }) => {
      ipcMain.removeHandler("backend:action");
      ipcMain.handle("backend:action", () => ({ progress: {
        phase: "downloadingArchive", fraction: 0.6, detail: "Downloading Sloppy backend"
      } }));
    });
    await install.click();
    await start.getByRole("progressbar").waitFor();
    await shot(start, "20-progress");
    await (await desktop.browserWindow(start)).evaluate(win => win.webContents.send("backend:progress", { error: "Could not download the release." }));
    await start.getByRole("heading", { name: "Installation failed" }).waitFor();
    await shot(start, "20-failure");
    await start.getByRole("button", { name: "Retry" }).click();
    await start.getByRole("progressbar").waitFor();
    await (await desktop.browserWindow(start)).evaluate(win => win.webContents.send("backend:progress", { version: "v1.0.0" }));
    await start.getByRole("button", { name: "Start and connect" }).waitFor();
    await shot(start, "20-ready");
    await start.getByRole("button", { name: "Back", exact: true }).click();
  }
  await address.fill("http://server.example.test");
  await start.getByRole("button", { name: "Connect", exact: true }).click();
  await start.getByText("Use HTTPS for a remote Sloppy Core.").waitFor();
  await shot(start, "18-error");
  await address.fill(api);
  const ready = desktop.waitForEvent("window");
  const connected = start.waitForEvent("close");
  await start.getByRole("button", { name: "Connect", exact: true }).click();
  const page = await ready;
  await connected;
  const message = page.getByRole("textbox", { name: "Message", exact: true });
  await page.waitForFunction(() => document.visibilityState === "visible");
  await message.fill("Keep this draft");
  await page.getByRole("button", { name: "Browse", exact: true }).click();
  await browser.waitForFunction(() => document.visibilityState === "visible");
  await browser.locator("#tabs").getByRole("button", { name: "Sample /demo", exact: true }).first().click();
  await browser.getByRole("button", { name: "Assistant", exact: true }).click();
  await browser.getByLabel("Message an agent").fill("Summarize this page.");
  await shot(browser, "84-assistant");
  await browser.getByRole("button", { name: "Continue in Work" }).click();
  await page.waitForFunction(() => document.visibilityState === "visible");
  await page.waitForFunction(() => document.querySelector(".agent-chat-compose-input")?.innerText.includes("Summarize this page."));
  assert((await message.innerText()).includes("Keep this draft"));
  assert((await message.innerText()).includes(api + "/demo"));
  await page.getByRole("button", { name: "Open settings" }).click();
  const settings = page.getByRole("dialog", { name: "Settings", exact: true });
  await settings.getByRole("button", { name: "Remote", exact: true }).click();
  await settings.getByText("Personal Core", { exact: true }).waitFor();
  await settings.getByText("Build Core", { exact: true }).waitFor();
  await settings.getByText("Online", { exact: true }).waitFor();
  assert(await settings.locator("article.desktop-pref-row").count() >= 5);
  await shot(page, "98-directory");
  await settings.getByRole("button", { name: "Manage devices in Console" }).click();
  assert.equal(await desktop.evaluate(() => globalThis.consoleTest.opens.at(-1)), "https://console.sloppy.team");
  const search = settings.getByRole("searchbox", { name: "Search settings" });
  await search.fill("Updates");
  await settings.getByRole("button", { name: "Updates", exact: true }).click();
  await search.clear();
  await settings.getByRole("button", { name: "Check for Backend Updates" }).click();
  await settings.getByText("Update available · 1.1.0").waitFor();
  const check = settings.getByRole("button", { name: "Check for Client Updates" });
  await check.click();
  await settings.getByText(/No matching Electron package/).waitFor();
  await shot(page, "123-versions");
  await desktop.evaluate(() => { globalThis.consoleTest.releaseError = true; });
  await check.click();
  await settings.getByRole("alert").filter({ hasText: "Could not check" }).waitFor();
  await desktop.evaluate(() => Object.assign(globalThis.consoleTest, { releaseError: false, published: true }) && true);
  await check.click();
  await settings.getByText("Sloppy Electron 1.2.3 is available.").waitFor();
  await shot(page, "140-available");
  await settings.getByRole("button", { name: "View release", exact: true }).click();
  assert.equal(await desktop.evaluate(() => globalThis.consoleTest.opens.at(-1)), "https://github.com/TeamSloppy/Sloppy/releases");
  await settings.getByRole("button", { name: "Later" }).click();
  await settings.getByText("Update dismissed.").waitFor();
  console.log("123, 140 · Core and client releases, no matching build, check failure, view and dismiss passed");
  await page.keyboard.press("Escape");
  console.log("98 · Refreshed personal and shared instances, registered devices and Console controls");
  if (process.platform !== "win32") {
    await page.getByLabel("Instances", { exact: true }).click();
    const selected = desktop.waitForEvent("window", { timeout: 6500 });
    await page.getByRole("button", { name: /Personal Core/ }).click();
    const connection = await selected;
    const verification = connection.getByRole("dialog");
    await verification.getByText("Personal Core", { exact: true }).waitFor();
    await verification.getByLabel("Server fingerprint or connection link").waitFor();
    await verification.getByRole("button", { name: "Cancel" }).click();
    await connection.close();
    console.log("Machine picker selected the intended instance and opened its verification flow");
  }
  await page.getByLabel("Instances", { exact: true }).click();
  const reopened = desktop.waitForEvent("window", {timeout: 6500});
  await page.getByRole("button", { name: "Sloppy Console", exact: true }).click();
  const picker = await reopened;
  await picker.getByText("Personal Core", { exact: true }).waitFor();
  await shot(picker, "16-switch");
  await picker.getByRole("button", { name: "Sign out", exact: true }).click();
  await picker.getByRole("button", { name: "Sign in to Console" }).waitFor();
  assert.equal(await picker.getByText("Personal Core", { exact: true }).count(), 0);
  await picker.close();
  console.log("18 · Core validation and retry, Work draft, Console from sidebar and signing out passed");
  offline = true;
  await page.reload();
  await page.getByText("Opening Sloppy…").waitFor();
  await shot(page, "19-loading");
  await page.getByText("Couldn’t open this workspace").waitFor();
  await shot(page, "19-retry");
  const changed = desktop.waitForEvent("window");
  await page.getByRole("button", { name: "Choose another server" }).click();
  const fallback = await changed;
  await fallback.getByLabel("Server address").waitFor();
  assert.equal(await fallback.getByLabel("Server address").inputValue(), api);
  await fallback.close();
  offline = false;
  await page.getByRole("button", { name: "Retry" }).click();
  await page.locator(".desktop-work-greeting").waitFor();
  await message.getByText("Keep this draft").waitFor();
  console.log("19–20 · Loading, error state, server switch, retry and local backend UI passed");
}

try {
  const start = await desktop.firstWindow();
  start.setDefaultTimeout(9000);
  await setupConsole();
  const browser = await checkBrowser(start);
  await checkConsole(start);
  await checkSelfHosted(start, browser);
  assert.deepEqual(errors, []);
} catch (error) {
  const page = desktop.windows().at(-1);
  if (page) await shot(page, "failed-connection").catch(() => {});
  throw error;
} finally {
  await desktop.close();
  server.closeAllConnections();
  server.close();
  await rm(profile, { recursive: true, force: true });
}
