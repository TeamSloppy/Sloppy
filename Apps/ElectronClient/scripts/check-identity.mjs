import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { spawn } from "node:child_process";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { createServer } from "node:net";
import { setTimeout as delay } from "node:timers/promises";
import { once } from "node:events";
import electronBinary from "electron";
import { _electron as electron } from "../../../Dashboard/node_modules/playwright/index.mjs";

// Never configure an existing installation. Pick an ephemeral loopback port,
// start our own Core and confirm its PID before provisioning temporary users.
const coreBinary = process.env.SLOPPY_TEST_CORE;
if (!coreBinary) throw new Error("Set SLOPPY_TEST_CORE to a local sloppy executable.");
const appRoot = fileURLToPath(new URL("../", import.meta.url));
const root = await mkdtemp(join(tmpdir(), "sloppy-identity-test-"));
const output = process.env.SLOPPY_SCREENSHOTS;
const executablePath = process.env.SLOPPY_TEST_EXECUTABLE;
const probe = createServer();
await new Promise(resolve => probe.listen(0, "127.0.0.1", resolve));
const port = probe.address().port;
await new Promise(resolve => probe.close(resolve));
const base = "http://127.0.0.1:" + port;
const secret = () => randomBytes(22).toString("base64url") + "Aa1!";
const legacyToken = secret();
const password = secret();
const config = join(root, "core.json");
await writeFile(config, JSON.stringify({
  listen: { host: "127.0.0.1", port },
  clientPublicURL: "https://core.example.test",
  workspace: { basePath: root, name: "test" }, sqlitePath: "state.sqlite",
  auth: { token: legacyToken }, ui: { dashboardAuth: { enabled: true, token: legacyToken } },
  onboarding: { completed: true }, memory: { backend: "sqlite-local-vectors" },
  disableModelInference: true, models: [{ title: "Test", model: "mock:storyboard", apiKey: "", apiUrl: "" }]
}), { mode: 0o600 });
const core = spawn(coreBinary, ["run", "--config-path", config, "--no-gui", "--no-bootstrap-bulletin"],
  { cwd: root, stdio: "ignore", env: { PATH: process.env.PATH, HOME: root, USERPROFILE: root } });
let desktop;
let page;
async function post(path, token, body) {
  const response = await fetch(base + path, { method: "POST", redirect: "error", headers: {
    authorization: "Bearer " + token, "content-type": "application/json"
  }, body: JSON.stringify(body) });
  if (!response.ok) throw new Error(path + " returned " + response.status + " " + (await response.json()).error);
  return response.json();
}
async function shot(name) {
  if (!output) return;
  await mkdir(output, { recursive: true });
  await page.evaluate(() => document.fonts.ready);
  await page.mouse.move(2, 2);
  await page.screenshot({ path: join(output, name + ".png"), scale: "css", animations: "disabled" });
}
const button = name => page.getByRole("button", { name, exact: true });
const input = name => page.getByLabel(name, { exact: true });
async function reset() {
  // The profile only exists for this test.
  await page.evaluate(() => { localStorage.clear(); sessionStorage.clear(); });
  await page.reload();
  await page.getByRole("heading", { name: "Sign in to Sloppy" }).waitFor();
}
async function credentials(login, value = password) {
  await input("Login").fill(login);
  await input("Password").fill(value);
}
async function submit(label, endpoint) {
  const response = page.waitForResponse(item => item.url().endsWith(endpoint) && item.request().method() === "POST", { timeout: 150000 });
  await button(label).click();
  const result = await response;
  assert(result.ok(), endpoint + " returned " + result.status());
  console.log(endpoint, result.status());
  await page.locator(".desktop-sidebar").waitFor();
  return result.json();
}

async function checkAccount() {
  const dialog = page.getByRole("dialog", { name: "Settings", exact: true });
  const nav = dialog.getByRole("navigation", { name: "Settings sections" });
  const visit = async name => {
    const search = dialog.getByRole("searchbox", { name: "Search settings" });
    await search.fill(name);
    await nav.getByRole("button", { name, exact: true }).click();
    await search.clear();
  };
  await page.waitForFunction(() => performance.getEntriesByType("resource").some(r => r.name.includes("/migrations/sources")));
  const later = page.getByRole("dialog", { name: "Bring your work to Sloppy" });
  if (await later.isVisible()) await button("Later").click();
  await button("Open settings").click();
  await visit("Account");
  await input("Display name").fill("Workspace owner");
  await button("Save name").click();
  await dialog.getByText("Profile saved.").waitFor();
  await button("Users and security").click();
  await dialog.getByRole("group", { name: "Role for owner" }).waitFor();
  await shot("124-admin");
  await input("Token name").fill("Test extension");
  await button("Generate token").click();
  await dialog.locator(".auth-created-token").waitFor();
  await visit("Account");
  await dialog.getByText("Test extension", { exact: true }).waitFor();
  assert.equal(await input("Display name").inputValue(), "Workspace owner");
  await shot("91-profile");
  await button("Users and security").click();
  page.once("dialog", confirmation => confirmation.accept());
  await button("Revoke").click();
  await dialog.getByText("No application tokens yet.").waitFor();
  await visit("Remote");
  await dialog.locator(".desktop-preferences").getByRole("button", { name: "Connect Client" }).click();
  const code = dialog.getByLabel("One-time pairing code");
  await code.waitFor();
  const expiry = Date.parse(await dialog.locator("time").getAttribute("datetime"));
  assert(expiry > Date.now() && expiry - Date.now() <= 121000);
  assert.equal(await dialog.locator(".desktop-pairing").getByText("https://core.example.test").count(), 1);
  // This pairing is only valid on the ephemeral test Core, which is shut down below.
  await shot("122-qr");
  const before = await code.innerHTML();
  await button("Generate new QR").click();
  await code.waitFor();
  assert.notEqual(await code.innerHTML(), before);
  await visit("Users");
  await dialog.locator(".auth-panel").filter({ hasText: "Invite someone" }).scrollIntoViewIfNeeded();
  await shot("124-invite");
  await button("Create invite").click();
  const invite = await input("Invite token").inputValue();
  assert(invite);
  await visit("Account");
  await button("Sign out on this device").click();
  await page.getByRole("heading", { name: "Sign in to Sloppy" }).waitFor();
  console.log("91, 98, 122, 124 · Profile, token lifecycle, device pairing, invitations and sign out passed");
  return invite;
}

try {
  const until = Date.now() + 18000;
  let active;
  while (Date.now() < until && core.exitCode === null) {
    active = await fetch(base + "/health", { redirect: "error", signal: AbortSignal.timeout(800) }).then(r => r.json()).catch(() => null);
    if (active) break;
    await delay(120);
  }
  assert(core.pid && active?.pid === core.pid, "An isolated Core is required");
  const mode = await post("/v1/auth/mode", legacyToken, { mode: "login_password", confirmIrreversible: true });
  assert.equal(mode.bootstrapRequired, true);
  desktop = await electron.launch({
    executablePath: executablePath || electronBinary, cwd: appRoot, timeout: 20000,
    args: [...(executablePath ? [] : [appRoot]), "--user-data-dir=" + join(root, "profile")]
  });
  const welcome = await desktop.firstWindow();
  await welcome.getByRole("button", { name: /Connect to Sloppy/ }).click();
  await welcome.getByRole("button", { name: /Connect to a self-hosted server/ }).click();
  await welcome.getByLabel("Server address").fill(base);
  const ready = desktop.waitForEvent("window");
  await welcome.getByRole("button", { name: "Connect", exact: true }).click();
  page = await ready;
  page.setDefaultTimeout(90000);
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  await page.getByRole("heading", { name: "Create Sloppy account" }).waitFor();
  await shot("24-admin");
  await input("Name").fill("Test owner");
  await credentials("owner");
  await input("Confirm password").fill(secret());
  await button("Create account").click();
  await page.getByText("Passwords don’t match.").waitFor();
  await input("Confirm password").fill(password);
  const admin = await submit("Create account", "/v1/auth/bootstrap");
  assert(admin.accessToken);
  console.log("24 · Created the first admin on a fresh isolated database");
  await reset();
  await shot("21-login");
  assert.equal(await input("Login").getAttribute("autocomplete"), "username");
  assert.equal(await input("Password").getAttribute("autocomplete"), "current-password");
  assert(!await button("Sign in").isEnabled());
  await credentials("owner", secret());
  await button("Sign in").click();
  await page.getByRole("alert").waitFor();
  await shot("21-rejected");
  await credentials("owner");
  const user = await submit("Sign in", "/v1/auth/login");
  console.log("21 · Invalid and valid password sign-in passed");
  const pair = await post("/v1/auth/device-pairing", user.accessToken, { clientName: "Sloppy Electron", ttlSeconds: 120 });
  await reset();
  await button("QR").click();
  await shot("22-qr");
  await input("Pairing link").fill(pair.setupCode);
  await button("Sign in").click();
  await page.getByRole("alert").filter({ hasText: "another server" }).waitFor();
  await input("Pairing link").fill("");
  await shot("22-rejected");
  const query = new URLSearchParams({ scheme: "http", host: "127.0.0.1", port: String(port), pairingToken: pair.token });
  await input("Pairing link").fill("sloppy://connect?" + query);
  await submit("Sign in", "/v1/auth/device-pairing/redeem");
  console.log("22 · Rejected a foreign address and redeemed a temporary Core pairing");
  await reset();
  await button("Token").click();
  await shot("23-token");
  const token = input("Dashboard access token");
  assert.equal(await token.getAttribute("type"), "password");
  await token.fill(user.accessToken);
  await button("Sign in").click();
  await page.locator(".desktop-sidebar").waitFor();
  console.log("23 · Token sign-in passed");
  const invite = await checkAccount();
  await button("Create account with invite").click();
  await shot("25-invite");
  await input("Name").fill("Test member");
  await credentials("member");
  await input("Confirm password").fill(password);
  await input("Invite token").fill(invite);
  const member = await submit("Create account", "/v1/auth/register");
  assert.equal(member.user.role, "user");
  await button("Open settings").click();
  await page.getByText("Server settings are managed by your administrator.").waitFor();
  await shot("25-member");
  await button("Sign out").click();
  await page.getByRole("heading", { name: "Sign in to Sloppy" }).waitFor();
  console.log("25 · Invited account created");
  const tokenResult = await post("/v1/auth/users/member/password-reset-token", user.accessToken);
  await button("Reset password").click();
  await shot("26-reset");
  await input("Login").fill("member");
  await input("Recovery code or reset token").fill(tokenResult.resetToken);
  const newPassword = secret();
  await input("New password").fill(newPassword);
  await submit("Reset password", "/v1/auth/password-reset");
  await reset();
  await credentials("member", newPassword);
  await submit("Sign in", "/v1/auth/login");
  assert.deepEqual(errors, []);
  console.log("26 · Password reset and new login passed");
} catch (error) {
  if (page) console.log("Visible form:", (await page.locator(".desktop-auth-card, .desktop-startup").allInnerTexts()).join(" ").slice(0, 360));
  throw error;
} finally {
  await desktop?.close();
  if (core.exitCode === null && core.pid) {
    const ended = once(core, "exit");
    core.kill();
    const timeout = setTimeout(() => core.kill("SIGKILL"), 3500);
    await ended;
    clearTimeout(timeout);
  }
  await rm(root, { recursive: true, force: true });
}
