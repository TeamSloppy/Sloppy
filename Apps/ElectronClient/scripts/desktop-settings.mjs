import assert from "node:assert/strict";

const button = (where, name) => where.getByRole("button", { name, exact: true });
const preferences = page => page.evaluate(() => window.sloppyDesktop.preferences());

// Test only with the ephemeral Core served by check-desktop. Never dispatch
// migration writes to the developer's Core or read credentials from disk.
export function settingsFixture(sources) {
  const transfers = [];
  const ranges = [];
  const nodes = [];
  const plugins = [];
  const receipts = [];
  const pkg = { id: "demo", name: "Release helpers", version: "1.0", sha256: "a".repeat(64) };
  const store = { registryId: "local", ...pkg, latestVersion: pkg.version, description: "Test checklist package" };
  const registry = { id: "local", name: "Demo registry", baseURL: "https://example.test/registry", enabled: true, isDefault: true };
  const storage = { limitGB: 32, usedBytes: 120000000 };
  const agent = {
    documents: { heartbeatMarkdown: "Check for replies", agentsMarkdown: "Keep these instructions" },
    selectedModel: "demo/model", availableModels: [], role: "Test assistant"
  };
  let attempt = 0;
  const job = {
    id: "transfer", stage: "import", createdAt: "2026-01-03", status: "running",
    outcomes: [], warnings: [], totalItems: 1, totalBytes: 120, uploadedBytes: 120
  };
  const migrated = { id: "skill", category: "skill", title: "Release checklist", agentID: "avery" };
  function respond(url, body, contentType, raw) {
    const path = url.pathname;
    if (path === "/v1/agent-plugins") return plugins;
    if (path === "/v1/agent-plugin-registries") return [registry];
    if (path === "/v1/agent-plugin-catalog") return { packages: [store], warnings: [] };
    if (path === "/v1/agent-plugins/uploads") {
      receipts.push({ contentType, raw });
      return { id: "upload" };
    }
    if (path === "/v1/agent-plugins/inspections") {
      receipts.push(body.source);
      return { id: "inspection", trust: "unverified", sha256: pkg.sha256, warnings: [],
        manifest: { ...pkg, inputs: [{ id: "key", kind: "secret", title: "Test key", required: true }], components: { skills: [{ id: "notes" }] } } };
    }
    if (path === "/v1/agent-plugins/plans") {
      receipts.push(body);
      return { id: "plan", inspectionId: body.inspectionId, packageId: pkg.id, version: pkg.version, sha256: pkg.sha256,
        requiresCommandApproval: true, requiresTrustConfirmation: true, approvalHash: "bound-to-test-plan", warnings: [],
        changes: [{ id: "notes", title: "Install skill", detail: "Release notes" }],
        commands: [{ id: "sample", executable: "example", arguments: ["--version"] }] };
    }
    if (path === "/v1/agent-plugins/install") {
      receipts.push(body);
      plugins.push({ ...pkg, status: "installed", source: { kind: "upload" } });
      return { id: "demo", status: "completed", message: "Installed", progress: 1 };
    }
    if (path === "/v1/config/worktrees") {
      if (body.limitGB) storage.limitGB = body.limitGB;
      return storage;
    }
    if (path === "/v1/config/worktrees/cleanup") return { storage, removedCount: 0 };
    if (path === "/v1/channel-approvals/users") return [
      { id: "demo", displayName: "Demo editor", platform: "telegram", platformUserId: "123", status: "approved", createdAt: new Date().toISOString() },
      { id: "example", displayName: "Demo guest", platform: "discord", platformUserId: "456", status: "blocked", createdAt: new Date().toISOString() }
    ];
    if (path === "/v1/agents/avery/config" && this.preferences) {
      Object.assign(agent, body);
      return agent;
    }
    if (path === "/v1/node/mesh/nodes") return nodes;
    if (path === "/v1/node/mesh/invites/accept") {
      if (body.token !== "slp_mesh_demo") return {};
      nodes.push({ id: "local", status: "online", name: "Personal Mac" },
        { id: "build", status: "offline", name: "Build server" });
      return nodes[1];
    }
    if (path === "/v1/migrations") return [{ ...job, status: "completed" }];
    if (path === "/v1/migrations/scan") {
      transfers.push(body);
      const item = { source: sources[0], profile: "default", projectPath: "/demo/project",
        files: [], messages: [], warnings: [] };
      return { sources: body.sources, warnings: [], items: [
        { ...item, id: "skill", externalID: "skill", category: "skill", title: "Release checklist" },
        { ...item, id: "chat", externalID: "chat", category: "session", title: "Brainstorm" }
      ] };
    }
    if (path === "/v1/migrations/preview") {
      transfers.push(body);
      return { totalBytes: 120, counts: { skill: 1 }, duplicates: [], conflicts: [], warnings: [] };
    }
    if (path === "/v1/migrations/import" || path === "/v1/migrations/transfer/resume") {
      transfers.push(body);
      attempt++;
      return job;
    }
    if (path === "/v1/migrations/transfer") {
      return attempt === 1 ? { ...job, status: "failed", outcomes: [{ ...migrated, status: "error", message: "Transfer interrupted." }] }
        : { ...job, status: "completed", outcomes: [{ ...migrated, status: "imported" }] };
    }
    if (path === "/v1/usage/breakdown") {
      return { requestCount: 3, reportedRequestCount: 3, completeRequestCount: 3, groups: [], calls: [],
        providerUsage: { prompt: 600, completion: 60, cachedInput: 18, cacheCreationInput: 0, reasoning: 0 } };
    }
    if (path === "/v1/token-usage" && url.searchParams.has("from")) {
      const row = { channelId: "agent:avery:session:session-0", promptTokens: 200, completionTokens: 20,
        totalTokens: 220, cachedInputTokens: 6 };
      const from = Date.parse(url.searchParams.get("from"));
      const to = Date.parse(url.searchParams.get("to"));
      ranges.push([from, to]);
      if (to - from > 4 * 86400000) return { items: Array.from({ length: 1000 }, (_, id) => ({ ...row, id: String(id) })) };
      return { items: [{ ...row, id: String(from) }, { ...row, id: String(to) }] };
    }
  }
  return { respond, ranges, transfers, agent, receipts, preferences: false };
}

export async function checkSettings(page, fixture, shot, chatTitle, getConfig) {
  const dialog = page.getByRole("dialog", { name: "Settings", exact: true });
  const nav = dialog.getByRole("navigation", { name: "Settings sections" });
  const search = dialog.getByRole("searchbox", { name: "Search settings" });
  async function visit(name) {
    await search.fill(name);
    await button(nav, name).click();
    await search.clear();
  }
  async function choose(label, name) {
    await dialog.getByRole("combobox", { name: label, exact: true }).click();
    await dialog.getByRole("option", { name, exact: true }).click();
    await page.waitForFunction(([key, target]) => {
      const field = [...document.querySelectorAll("dialog input")].find(node => node.getAttribute("aria-label") === key);
      return field?.value === target;
    }, [label, name]);
  }
  await button(page, "Open settings").click();
  await visit("General");
  await choose("Search engine", "DuckDuckGo");
  await choose("Open links in", "Sloppy");
  if ((await preferences(page)).macOS) await choose("When the last window closes", "Quit Sloppy");
  await button(dialog, "Blue").click();
  await page.keyboard.press("Escape");
  await dialog.waitFor({ state: "hidden" });
  await button(page, "Open settings").click();
  await visit("General");
  const prefs = await preferences(page);
  assert.equal(prefs.engine, "duckduckgo");
  assert.equal(prefs.openLinks, "sloppy");
  assert(prefs.quitOnClose);
  assert.equal(await button(dialog, "Blue").getAttribute("aria-pressed"), "true");
  await button(dialog, "Graphite").click();
  await choose("Open links in", "System browser");
  await visit("Sloppy Backend");
  await dialog.getByText("Release verification").waitFor();
  await visit("Mesh");
  await dialog.getByText("No connected nodes").waitFor();
  const invite = dialog.getByLabel("Invite token", { exact: true });
  assert(!await button(dialog, "Connect").isEnabled());
  await invite.fill("slp_mesh_invalid");
  await button(dialog, "Connect").click();
  await dialog.getByRole("alert").filter({ hasText: "Could not join this mesh" }).waitFor();
  await invite.fill("slp_mesh_demo");
  await button(dialog, "Connect").click();
  await dialog.getByRole("button", { name: /Build server/, pressed: true }).waitFor();
  await dialog.getByRole("button", { name: /Personal Mac/ }).click();
  await visit("General");
  await visit("Mesh");
  await dialog.getByRole("button", { name: /Personal Mac/, pressed: true }).waitFor();
  assert.equal(await invite.inputValue(), "");
  await shot(page, "99-connected");
  console.log("99 · Empty mesh, invalid invite, successful test invitation and persisted node choice passed");
  const save = dialog.locator(".settings-toast--visible");
  const input = name => dialog.getByLabel(name, { exact: true });
  const nextSave = () => page.waitForResponse(response => response.url().endsWith("/v1/config") && response.request().method() === "PUT");
  await visit("Providers");
  await dialog.getByText("Custom", { exact: true }).waitFor();
  const customWrite = nextSave();
  const model = input("Model");
  await model.fill("mock:edited");
  await model.press("Enter");
  await customWrite;
  assert.equal(getConfig().models[0].model, "mock:edited");
  assert.notEqual(getConfig().models[0].providerCatalogId, "openai-api");
  assert.equal(getConfig().models[0].apiUrl, "");
  await button(dialog, "Add provider").click();
  await shot(page, "100-add");
  const add = nextSave();
  await dialog.getByRole("option", { name: /Ollama/ }).click();
  await add;
  assert.equal(getConfig().models.at(-1).providerCatalogId, "ollama");
  await button(dialog, "Test connection").click();
  await dialog.getByText("Loaded 1 models from Ollama").waitFor();
  await model.click();
  await model.fill("Test model");
  await dialog.locator(".provider-model-option").filter({ hasText: "Test model" }).first().waitFor();
  await shot(page, "100-model");
  const picked = nextSave();
  await dialog.locator(".provider-model-option").filter({ hasText: "Test model" }).last().click();
  await picked;
  assert.equal(getConfig().models.at(-1).model, "demo/model");
  await shot(page, "100-ollama");
  console.log("100 · Preserved custom model type, added a test provider and selected a model from its catalog");

  await visit("Semantic Decisions");
  await button(dialog, "Shadow").click();
  await button(save, "Cancel").click();
  assert.equal(await button(dialog, "Disabled").getAttribute("aria-pressed"), "true");
  await visit("Proactivity");
  await button(dialog, "Proactive attention").click();
  assert.equal(await input("Check interval (minutes)").inputValue(), "30");
  await shot(page, "102-proactive");
  await button(dialog, "Checklist").click();
  await dialog.getByRole("textbox", { name: /Tell your agent/ }).fill("Read the test inbox");
  await button(dialog, "Save changes").click();
  await dialog.getByText("Settings saved.").waitFor();
  assert.equal(fixture.agent.documents.agentsMarkdown, "Keep these instructions");
  assert.equal(fixture.agent.documents.heartbeatMarkdown, "Read the test inbox");
  assert.equal(fixture.agent.heartbeat.mode, "checklist");
  assert.equal(fixture.agent.heartbeat.intervalMinutes, 5);
  assert.equal(fixture.agent.heartbeat.enabled, false);
  await visit("Search Tools");
  await button(dialog, "Brave").click();
  assert.equal(await input("Brave API key").getAttribute("type"), "password");
  const searchSave = nextSave();
  await button(save, "Apply").click();
  await searchSave;
  assert.equal(getConfig().searchTools.activeProvider, "brave");
  await visit("Channels");
  await dialog.getByText("Telegram", { exact: true }).waitFor();
  await dialog.getByText("Discord", { exact: true }).waitFor();
  await dialog.getByRole("spinbutton", { name: /Close inactive/ }).fill("8");
  await button(save, "Cancel").click();
  await visit("Agent Plugins");
  await dialog.getByText("No Agent Plugins").waitFor();
  await button(dialog, "Store").click();
  await button(dialog, "Inspect package").waitFor();
  await shot(page, "105-store");
  await button(dialog, "Inspect package").click();
  await button(dialog.locator(".desktop-agent-plugins"), "Cancel").click();
  assert.equal(fixture.receipts[0].registryId, "local");
  await button(dialog, "Registries").click();
  await dialog.getByText("Demo registry", { exact: true }).waitFor();
  await shot(page, "105-registries");
  await button(dialog, "Installed").click();
  await dialog.locator(".desktop-agent-plugins input[type=file]").setInputFiles({
    name: "example.zip", mimeType: "application/zip", buffer: Buffer.from("PK-fixture")
  });
  await input("Test key").waitFor();
  assert.deepEqual(fixture.receipts[1], { contentType: "application/zip", raw: "PK-fixture" });
  assert.equal(fixture.receipts[2].uploadId, "upload");
  assert(!await button(dialog, "Review").isEnabled());
  assert.equal(await input("Test key").getAttribute("type"), "password");
  await input("Test key").fill("demo");
  await input("Avery").check();
  await button(dialog, "Review").click();
  const install = button(dialog, "Install");
  await install.waitFor();
  assert.deepEqual(fixture.receipts[3].agentIds, ["avery"]);
  assert(!await install.isEnabled());
  await input("I approve these commands").check();
  assert(!await install.isEnabled());
  await input("I trust this unverified ZIP source").check();
  await button(dialog, "Back").click();
  await button(dialog, "Review").click();
  await install.waitFor();
  assert(!await install.isEnabled());
  await shot(page, "105-review");
  await input("I approve these commands").check();
  await input("I trust this unverified ZIP source").check();
  await install.click();
  await button(dialog, "Uninstall").waitFor();
  assert.deepEqual(fixture.receipts.at(-1), { planId: "plan", approvalHash: "bound-to-test-plan", trustConfirmed: true, commandsApproved: true });
  await shot(page, "105-installed");
  console.log("105 · Agent plugin registry, ZIP upload, inspection, explicit review and local test confirmation passed");
  await visit("Node Host");
  await dialog.getByRole("textbox", { name: /Node IDs/ }).fill("local\nbuild");
  await button(save, "Cancel").click();
  await visit("Visor");
  await dialog.getByRole("spinbutton", { name: /Branch Timeout/ }).fill("321");
  await button(save, "Cancel").click();
  await visit("ACP");
  await dialog.locator(".desktop-runtime-prefs").getByRole("checkbox", { name: "Enabled", exact: true }).first().check();
  await dialog.getByText("ACP targets", { exact: true }).waitFor();
  await shot(page, "108-targets");
  await button(save, "Cancel").click();
  await visit("Proxy");
  const toggle = dialog.locator(".desktop-runtime-prefs").getByRole("checkbox", { name: "Enabled", exact: true });
  await toggle.check();
  await choose("Proxy type", "HTTPS");
  assert.equal(await input("Password").getAttribute("type"), "password");
  await input("Host").fill("demo.example.test");
  await shot(page, "109-enabled");
  await button(save, "Cancel").click();
  await visit("Git Sync");
  await button(dialog, "Manual").click();
  assert(await input("Sync Time").isDisabled());
  await button(dialog, "Weekdays").click();
  await input("Repository").fill("example/project");
  await button(save, "Cancel").click();
  console.log("106–110 · Node list, Visor, ACP target access, proxy fields, schedule and cancellation passed");
  await visit("Worktrees");
  await input("Storage limit (GB)").fill("12");
  await button(dialog, "Save limit").click();
  await button(dialog, "Refresh usage").click();
  assert.equal(await input("Storage limit (GB)").inputValue(), "12");
  page.once("dialog", confirmation => confirmation.accept());
  await button(dialog, "Clean up worktrees…").click();
  await dialog.getByText("No worktrees were eligible for cleanup.").waitFor();
  await shot(page, "111-cleanup");
  await visit("Config");
  const raw = input("Raw configuration JSON");
  const original = await raw.inputValue();
  await raw.fill("{");
  await dialog.getByText("Invalid JSON", { exact: true }).waitFor();
  assert(!await button(save, "Apply").isEnabled());
  assert.equal(await raw.evaluate(node => getComputedStyle(node).backgroundColor), "rgba(0, 0, 0, 0)");
  await shot(page, "112-invalid");
  await button(save, "Cancel").click();
  assert.equal(await raw.inputValue(), original);
  console.log("101–104, 112 · Routing, agent preferences, search, channels, invalid JSON and cancellation passed");
  await visit("Model routing");
  await button(dialog, "Add Alias").click();
  await dialog.getByPlaceholder("Alias name").last().fill("editor");
  await dialog.getByLabel("Model", { exact: true }).last().fill("demo/fast");
  await dialog.getByLabel("Model", { exact: true }).last().press("Enter");
  const aliasSave = nextSave();
  await button(save, "Apply").click();
  await aliasSave;
  assert.equal(getConfig().modelRouting.editor, "demo/fast");
  await dialog.getByText("Config saved", { exact: true }).waitFor();
  await shot(page, "113-alias");
  await dialog.locator(".desktop-aliases").getByRole("button", { name: "Remove" }).last().click();
  await button(save, "Cancel").click();
  await visit("Sessions");
  await dialog.getByRole("button", { name: /Approval mode:/ }).click();
  await shot(page, "114-modes");
  await dialog.getByRole("menuitemradio", { name: /Approve for me/ }).click();
  await button(save, "Cancel").click();
  await visit("Approvals");
  await dialog.getByText("Demo editor").waitFor();
  await input("Search channel users").fill("guest");
  await dialog.getByText("Demo editor").waitFor({ state: "hidden" });
  await dialog.getByText("Demo guest").waitFor();
  await shot(page, "115-filter");
  await visit("MCP");
  await button(dialog, "Add Server").click();
  await input("Server ID").fill("example");
  await dialog.getByRole("tab", { name: /http/i }).click();
  await shot(page, "116-http");
  await dialog.getByRole("tab", { name: /stdio/i }).click();
  await shot(page, "116-stdio");
  await button(save, "Cancel").click();
  await visit("Browser");
  await dialog.getByRole("checkbox", { name: /Run headless/ }).click();
  await button(save, "Cancel").click();
  await visit("Voice Mode");
  await dialog.locator('label[for="voice-mode-enabled"]').click();
  await dialog.getByRole("group", { name: "Voice source" }).waitFor();
  await shot(page, "118-options");
  await button(save, "Cancel").click();
  await visit("TUI");
  await dialog.getByPlaceholder("code --reuse-window").fill("example");
  await button(save, "Cancel").click();
  await visit("UI");
  assert.equal(await dialog.getByText("Brutalist").count(), 0);
  await visit("Compactor");
  await dialog.getByRole("checkbox", { name: "Enabled", exact: true }).first().check();
  await input("Retry Max Attempts").fill("6");
  await button(save, "Cancel").click();
  await visit("Image Generation");
  await dialog.getByText("Enable paid image generation").waitFor();
  console.log("113–121, 125 · Aliases, chat defaults, channel search, MCP, browser, voice, TUI and compaction passed");
  await visit("Usage");
  await button(dialog, "Open chat").waitFor();
  const totals = dialog.locator(".desktop-usage-totals dd");
  assert.deepEqual(await totals.allInnerTexts(), ["660", "600", "60", "3", "1", "18", "0", "0"]);
  const [whole, first, last] = fixture.ranges.slice(-3);
  assert.deepEqual([first[0], last[1]], whole);
  assert.equal(first[1], last[0]);
  await shot(page, "94-by-chat");
  await button(dialog, "Today").click();
  await page.waitForFunction(() => document.querySelector(".desktop-usage-totals dd")?.innerText === "440");
  await button(dialog, "Custom").click();
  await dialog.getByLabel("From", { exact: true }).fill("2038-01-01");
  await dialog.getByRole("alert").filter({ hasText: "Choose an end date" }).waitFor();
  await button(dialog, "7 days").click();
  await button(dialog, "Open chat").click();
  await dialog.waitFor({ state: "hidden" });
  await page.getByRole("tabpanel", { name: chatTitle }).waitFor();
  console.log("90–94 · Preferences, period splitting, boundary deduplication and reopening a chat passed");
}

export async function checkImport(page, fixture, shot) {
  const region = page.getByRole("region", { name: "Data migration" });
  const click = async name => button(region, name).click();
  await region.locator(".migration-choice").first().waitFor();
  await shot(page, "95-migration");
  await region.getByText("Previous migrations", { exact: true }).click();
  await button(region, "Open / resume").waitFor();
  await region.locator(".migration-manual summary").click();
  await click("Claude");
  await region.locator(".migration-manual input").fill("/demo/more");
  await shot(page, "95-folder");
  await click("Analyze sources");
  await region.getByRole("checkbox", { name: /Brainstorm/ }).uncheck();
  assert.deepEqual(fixture.transfers[0].sources.at(-1), { id: "manual", kind: "claude", path: "/demo/more", readable: true });
  await shot(page, "96-select");
  await click("Choose destinations");
  await region.locator(".migration-row summary").click();
  await click("Avery");
  await region.getByPlaceholder("Destination folder (optional)").fill("/demo/target");
  await shot(page, "96-destinations");
  await click("Preview");
  await button(region, "Transfer selected data").waitFor();
  const preview = fixture.transfers[1];
  assert.deepEqual(preview.agentMappings, { "codex:default": "avery" });
  assert.deepEqual(preview.projectMappings, { "/demo/project": "/demo/target" });
  assert.deepEqual(preview.items.map(item => item.id), ["skill"]);
  await shot(page, "96-preview");
  await click("Transfer selected data");
  await region.getByRole("progressbar").waitFor();
  assert.deepEqual(fixture.transfers[2], preview);
  await shot(page, "97-transfer");
  await button(region, "Retry / resume").waitFor();
  await shot(page, "97-retry");
  await click("Retry / resume");
  await region.getByRole("heading", { name: "completed", exact: true }).waitFor();
  await region.getByRole("link", { name: "Open agent / chat" }).waitFor();
  await shot(page, "97-completed");
  console.log("95–97 · Analyzed temporary sources, mapped destinations and resumed a failed test import");
}
