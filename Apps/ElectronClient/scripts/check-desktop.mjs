import assert from "node:assert/strict";
import { createServer } from "node:http";
import { mkdir, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import electronBinary from "electron";
import { _electron as electron } from "../../../Dashboard/node_modules/playwright/index.mjs";
import { checkImport, checkSettings, settingsFixture } from "./desktop-settings.mjs";
import { checkNavigation } from "./desktop-navigation.mjs";

const appRoot = fileURLToPath(new URL("../", import.meta.url));
const profile = await mkdtemp(join(process.env.SLOPPY_TEST_TMPDIR || tmpdir(), "sloppy-desktop-test-"));
const output = process.env.SLOPPY_SCREENSHOTS;
const paths = [];
const now = new Date().toISOString();
let config = { onboarding: { completed: true }, ui: {}, models: [] };
const projects = Array.from({ length: 36 }, (_, index) => ({
  id: index ? "project-" + index : "product-launch",
  name: index ? "Project " + String(index).padStart(2, "0") : "Product Launch",
  tasks: [], channels: []
}));
projects[0].tasks = [{ id: "PRODUCT-LAUNCH-1", title: "Verify launch notes", status: "backlog", priority: "medium", createdAt: now, updatedAt: now }];
projects[0].icon = "rocket_launch";
projects[0].directoryPaths = ["/demo/workspaces/team/desktop/repository-with-a-long-name"];
const agents = [{ id: "avery", displayName: "Avery" }, { id: "review", displayName: "Reviewer" }];
let openingScene = true;
const titles = ["Plan the release", "Review the checklist", "Prepare launch notes", "Check screenshots", "Meet the team",
  "Fix a flaky test", "Update the documentation", "Verify the install flow", "Organize project files", "Check performance"];
const sessions = Array.from({ length: 36 }, (_, index) => ({
  id: "session-" + index, projectId: projects[index].id, agentId: "avery",
  title: index ? titles[(index - 1) % titles.length] + " for project " + index : "Launch checklist",
  kind: "chat", createdAt: now, updatedAt: now, messageCount: 0
}));
const sources = ["codex", "claude", "hermes"].map(kind => ({
  id: kind, kind, path: "/demo/" + kind, readable: true
}));
const sent = [];
const settings = settingsFixture(sources);
const approvals = [];
const decisions = [];
let interrupted = false;
let planAnswer;
function approval(id) {
  return { id, status: "pending", agentId: "avery", sessionId: "session-0", tool: "files.read",
    arguments: { path: "README.md" }, reason: "Read the release notes.", createdAt: now };
}
let failNextMessage = false;
let sendNotification;
const searchHit = {
  id: "hit-1", source: "agent", agentId: "avery", sessionId: "session-0", title: "Launch checklist",
  projectId: "product-launch", eventId: "review", kind: "message", role: "assistant", createdAt: now,
  snippet: "The release checklist is ready."
};
const history = [
  { id: "question", type: "message", message: { role: "user", segments: [{ kind: "text", text: "Check the release notes." }] } },
  { id: "inspect", type: "tool_call", toolCall: { id: "tool-1", tool: "files.read", arguments: { path: "README.md" } } },
  { id: "result", type: "tool_result", toolResult: { id: "tool-1", tool: "files.read", ok: true, data: { lines: 6 } } },
  { id: "review", type: "message", message: { role: "assistant", segments: [{ kind: "text", text: "The **release checklist** is ready.\n\n`npm test` passed.\n\n```sh\nnpm run build\n```" }] } }
].map((event) => ({ ...event, createdAt: now, sessionId: "session-0", agentId: "avery" }));
const question = {
  id: "question-1", type: "input_request", createdAt: now, sessionId: "session-1", agentId: "avery",
  inputRequest: { id: "plan", title: "Choose an environment", mode: "plan", questions: [
    { id: "where", question: "Which environment should we check?", options: [
      { id: "dev", label: "Development" }, { id: "test", label: "Staging" }
    ] }
  ] }
};
const planner = [];
const sites = [];
const findings = [];
const reviews = [];
const scheduled = [];
const automations = [];
let healthy = true;
let arcadiaConfigured = false;
const workerSessions = [];
let inspectorConversation;
let contextInputTokens = 1100;
const launchTarget = { id: "preview-target", hostName: "Test Mac", request: { name: "Web preview", target: "Dashboard", platform: "web" } };
const launchRuns = [];
const arcadiaProvider = { id: "arcadia-code-review", displayName: "Arcadia", capabilities: ["host_credentials"] };
const server = createServer(async (request, response) => {
  const path = new URL(request.url, "http://localhost").pathname;
  if (["/workspace-demo", "/launch-demo"].includes(path)) {
    const title = path === "/workspace-demo" ? "Dock sample website" : "Launch sample website";
    response.writeHead(200, { "content-type": "text/html" }).end(`<!doctype html><title>${title}</title><h1>${title}</h1>`);
    return;
  }
  const headers = {
    "content-type": "application/json",
    "access-control-allow-origin": "*",
    "access-control-allow-methods": "GET,POST,OPTIONS,PUT,PATCH,DELETE",
    "access-control-allow-headers": "*"
  };
  if (request.method === "OPTIONS") {
    response.writeHead(204, headers).end();
    return;
  }
  paths.push(request.method + " " + path);
  let raw = "";
  for await (const chunk of request) raw += chunk;
  const body = raw && request.headers["content-type"]?.includes("application/json") ? JSON.parse(raw) : {};
  const fixture = settings.respond(new URL(request.url, "http://localhost"), body, request.headers["content-type"], raw);
  let result = [];
  if (fixture !== undefined) result = fixture;
  else if (path === "/health") {
    if (!healthy) {
      response.writeHead(503, { ...headers, "access-control-expose-headers": "x-sloppy-request-id", "x-sloppy-request-id": "parity-check-id" })
        .end(JSON.stringify({ status: "unavailable" }));
      return;
    }
    result = { status: "ok", pid: 42 };
  }
  else if (path === "/v1/config") {
    if (request.method === "PUT") config = body;
    result = config;
  }
  else if (path === "/v1/auth/challenge") result = { mode: "token" };
  else if (path === "/v1/providers/probe") {
    result = { ok: true, message: "Connected.", models: [{ id: "demo/model", title: "Test model" }] };
  }
  else if (path === "/v1/migrations/sources") result = sources;
  else if (path === "/v1/search") result = { items: [searchHit], durationMs: 16, failedSources: 0, hasMore: false, indexing: false };
  else if (path === "/v1/search/document") result = { hit: searchHit, text: searchHit.snippet };
  else if (path === "/v1/projects") result = projects;
  else if (path === "/v1/memories") result = { total: 0, items: [] };
  else if (path === "/v1/actors/board") result = { nodes: [], teams: [], links: [] };
  else if (path === "/v1/projects/product-launch") result = projects[0];
  else if (path === "/v1/projects/product-launch/workflows") {
    result = [{ id: "check", name: "Check changes", projectId: "product-launch" }];
  }
  else if (path === "/v1/projects/product-launch/automations") {
    if (request.method === "POST") {
      result = { ...body, id: "daily", projectId: "product-launch" };
      automations.push(result);
    } else result = automations;
  }
  else if (path.endsWith("/queue")) {
    response.writeHead(404, headers).end(JSON.stringify({ error: "project_not_found" }));
    return;
  }
  else if (path.endsWith("/files")) result = [{ name: "README.md", path: "README.md", type: "file" }];
  else if (path.endsWith("/files/content")) result = { path: "README.md", language: "markdown", content: "# Project overview\n\nReview the release notes." };
  else if (path.endsWith("/source-control/working-tree")) result = {
    branch: "main", isRepository: true, linesAdded: 1, linesDeleted: 1,
    diff: "diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-Review the draft.\n+Review the release notes.\n"
  };
  else if (path === "/v1/agents" && request.method === "POST") { result = body; agents.push(body); }
  else if (path === "/v1/agents") result = openingScene ? agents.slice(0, 1) : agents;
  else if (/^\/v1\/agents\/[^/]+$/.test(path)) {
    result = agents.find(agent => agent.id === path.split("/")[3]);
    if (!result) { response.writeHead(404, headers).end("{}"); return; }
  }
  else if (path === "/v1/voice/config") result = { enabled: true, effectiveTranscriptionProvider: "openai", local: { enabled: false } };
  else if (path === "/v1/voice/transcriptions") result = { text: "Voice draft" };
  else if (path === "/v1/tool-approvals/pending") result = approvals;
  else if (path.startsWith("/v1/tool-approvals/")) {
    const index = approvals.findIndex(item => item.id === path.split("/")[3]);
    assert(index >= 0);
    decisions.push({ path, body });
    result = approvals.splice(index, 1)[0];
  }
  else if (path.endsWith("/input-requests/plan/answer")) {
    planAnswer = body;
    result = { accepted: true };
  }
  else if (path.endsWith("/control")) {
    interrupted = body.action === "interruptTree";
    result = { accepted: true };
  }
  else if (path === "/v1/providers/openai/chatgpt/status") result = { phase: "disconnected", models: [] };
  else if (path === "/v1/agent-sessions") result = openingScene
    ? [{ ...sessions[1], title: "task-PRODUCT-LAUNCH-2", projectId: projects[0].id }, sessions[0]]
    : new URL(request.url, "http://localhost").searchParams.get("includeWorkers") === "true" ? [...sessions, ...workerSessions] : sessions;
  else if (/\/sessions\/[^/]+\/status$/.test(path)) result = {
    runStage: path.includes("/worker-failed/") ? "interrupted" : path.includes("/session-0/") ? "done" : null,
    hasPendingInputRequest: false
  };
  else if (path === "/v1/agents/avery/sessions/session-0/launch") result = {
    configurations: [launchTarget], recommendedConfigurationID: launchTarget.id, runs: launchRuns
  };
  else if (path.endsWith("/sessions/session-0/launch/configurations/preview-target/start")) {
    result = { id: "preview-run", configurationID: launchTarget.id, status: "running", launchSucceeded: true, logs: "Preview ready",
      previewURL: `http://127.0.0.1:${server.address().port}/launch-demo` };
    launchRuns.unshift(result);
  }
  else if (path.endsWith("/sessions/session-0/launch/runs/preview-run/stop")) {
    launchRuns[0].status = "stopped";
    result = { configurations: [launchTarget], recommendedConfigurationID: launchTarget.id, runs: launchRuns };
  }
  else if (path === "/v1/token-usage") result = { contextUsage: { inputTokens: contextInputTokens, inputBudgetTokens: 2000 } };
  else if (path === "/v1/workspaces") result = { workspaces: [{ id: "board", title: "Launch board" }] };
  else if (path.endsWith("/workspace") && request.method === "PUT") {
    result = sessions.find(item => path.endsWith("/" + item.id + "/workspace"));
    result.workspaceIds = [body.workspaceId];
  }
  else if (path === "/v1/sites") result = { sites };
  else if (path === "/v1/sites/example/launch") result = { url: "https://example.test/launch" };
  else if (path === "/v1/sites/example") result = { site: Object.assign(sites[0], body) };
  else if (path === "/v1/code-reviews") {
    const params = new URL(request.url, "http://localhost").searchParams;
    result = { items: reviews.filter(review => review.roles.some(role => params.get("roles")?.split(",").includes(role))),
      providers: [{id: "example", displayName: "Example"}, arcadiaProvider], failures: {} };
  }
  else if (path.startsWith("/v1/code-reviews/example/")) {
    result = path.endsWith("/sessions") ? sessions.find(item => item.id === "session-0") : {
      description: "## Release checks\n\n- Update the release dashboard.\n- Review `app.config`.\n",
      sourceBranch: "release", targetBranch: "main", reviewers: ["Avery"], diff: "-Draft\n+Ready",
      comments: [{ id: "c", author: "Avery", body: "Looks good.\n\n<!-- review metadata -->\n\n<details>\n<summary>Review summary</summary>\n\n| Result |\n| --- |\n| Passed |\n\n</details>" }]
    };
  }
  else if (path.startsWith(`/v1/code-reviews/${arcadiaProvider.id}/`)) result = {
    comments: arcadiaConfigured ? [{ id: "arc", body: "Arcanum discussion loaded." }] : [], diff: "",
    commentsError: arcadiaConfigured ? undefined : "Connect an Arcadia token in Pull Requests settings to read Arcanum comments."
  };
  else if (path === `/v1/code-review-credentials/${arcadiaProvider.id}`) {
    if (request.method === "PUT") arcadiaConfigured = body.token === "fixture-arcanum-token";
    if (request.method === "DELETE") arcadiaConfigured = false;
    result = { providerId: arcadiaProvider.id, isConfigured: arcadiaConfigured };
  }
  else if (path.endsWith("/cron")) result = scheduled.filter(task => path.includes("/" + task.agentId + "/"));
  else if (path.includes("/cron/")) result = Object.assign(scheduled.find(task => path.endsWith("/" + task.id)), body);
  else if (path === "/v1/planner") result = { items: planner, reminders: [] };
  else if (path === "/v1/planner/items") {
    result = { id: "day-1", title: body.title, revision: 1, completed: false };
    planner.push(result);
  }
  else if (path.startsWith("/v1/planner/items/")) {
    if (path.endsWith("completion")) planner[0].completed = body.completed;
    else Object.assign(planner[0], body.draft);
    planner[0].revision++;
    result = planner[0];
  }
  else if (path.endsWith("/proactivity")) result = { findings: path.includes("/avery/") ? findings : [], sourceErrors: {} };
  else if (path.endsWith("/findings/check/action")) {
    if (body.action === "read") findings[0].readAt = now;
    if (body.action === "dismiss") findings[0].dismissedAt = now;
    result = findings[0];
  }
  else if (path.endsWith("/long-chat") && request.method === "POST") {
    result = { id: "long", title: "Conversation", agentId: path.split("/")[3], kind: "long_chat", updatedAt: now };
    sessions.unshift(result);
  }
  else if (path.endsWith("/sessions/inspector-session/long-chat")) result = inspectorConversation;
  else if (path.endsWith("/sessions/inspector-session/long-chat/tasks/inspector-task/retry")) {
    inspectorConversation.assignments[0].tasks[0].attempts.push({ id: "retry", number: 2, status: "queued" });
    result = inspectorConversation;
  }
  else if (path.endsWith("/title")) {
    result = sessions.find(item => path.endsWith("/" + item.id + "/title"));
    result.title = body.title;
  }
  else if (path.endsWith("/config")) result = { selectedModel: openingScene ? "mock:storyboard" : "demo/model", availableModels: [
    { id: "demo/model", title: "Demo" }, { id: "demo/fast", title: "Demo Fast", capabilities: ["reasoning"] }
  ] };
  else if (path.endsWith("/approval-policy") || path.endsWith("/chat-approval-default")) result = { mode: "ask_for_approval" };
  else if (path.endsWith("/sessions") && request.method === "POST") {
    result = { id: "created-" + sessions.length, title: body.title || "New chat", agentId: path.split("/")[3],
      projectId: body.projectId, kind: "chat", createdAt: now, updatedAt: now };
    sessions.unshift(result);
  }
  else if (path.endsWith("/messages") && request.method === "POST") {
    if (failNextMessage) {
      failNextMessage = false;
      response.writeHead(503, headers).end(JSON.stringify({ error: "unavailable" }));
      return;
    }
    sent.push({ path, body });
    result = { summary: sessions[0], appendedEvents: [] };
  }
  else if (path.endsWith("/sessions")) result = openingScene ? sessions.slice(0, 2) : sessions;
  else if (/\/sessions\/[^/]+$/.test(path)) {
    const summary = [...sessions, ...workerSessions].find(item => path.endsWith("/" + item.id));
    const events = summary?.id === "inspector-session" ? [history[0], {
      id: "delegated", type: "sub_session", createdAt: now,
      subSession: { childSessionId: "inspector-delegate", title: "Read the notes" }
    }, history.at(-1)] : summary?.id === "session-0" ? history.slice()
      : summary?.id === "session-1" && !planAnswer ? [question]
      : summary?.id === "session-2" ? [{ id: "working", createdAt: now, type: "run_status", runStatus: { stage: interrupted ? "interrupted" : "thinking" } }]
      : [];
    result = { summary, events };
  }
  response.writeHead(200, headers).end(JSON.stringify(result));
});

async function shot(page, name) {
  if (!output) return;
  await mkdir(output, { recursive: true });
  await page.evaluate(() => document.fonts.ready);
  await page.mouse.move(2, 2);
  await page.screenshot({ path: join(output, name + ".png"), animations: "disabled", scale: "css" });
}

function luminance(color) {
  const [red, green, blue] = color.match(/\d+/g).slice(0, 3).map(Number).map(value => {
    const channel = value / 255;
    return channel <= .04045 ? channel / 12.92 : ((channel + .055) / 1.055) ** 2.4;
  });
  return .2126 * red + .7152 * green + .0722 * blue;
}

async function checkMigration(page) {
  const dialog = page.getByRole("dialog", { name: "Bring your work to Sloppy" });
  await dialog.waitFor();
  assert(await dialog.evaluate(element => element.matches(":modal")));
  const colors = await dialog.getByRole("button").evaluateAll(buttons => buttons.map(button => {
    const style = getComputedStyle(button);
    return [style.color, style.backgroundColor];
  }));
  assert.equal(colors.length, 2);
  for (const [foreground, background] of colors) {
    const values = [luminance(foreground), luminance(background)];
    assert((Math.max(...values) + .05) / (Math.min(...values) + .05) >= 4.5, "Unreadable migration action");
  }
  await page.waitForFunction(() => document.querySelector(".desktop-chat-list-host")?.innerText.includes("Launch checklist"));
  await shot(page, "01-import");
  await page.keyboard.press("Escape");
  await dialog.waitFor({ state: "hidden" });
  await shot(page, "02-new-chat");
  openingScene = false;
  await page.reload();
  await page.locator(".desktop-work-greeting").first().waitFor();
  await page.waitForFunction(() => performance.getEntriesByType("resource").some(entry => entry.name.includes("/migrations/sources")));
  assert.equal(await dialog.count(), 0);
  sources.push({ id: "openclaw", kind: "openclaw", path: "/demo/openclaw", readable: true });
  await page.reload();
  await dialog.getByRole("button", { name: "Later" }).click();
  await dialog.waitFor({ state: "hidden" });
  sources.push({ id: "other", kind: "claude", path: "/demo/other", readable: true });
  await page.reload();
  await dialog.getByRole("button", { name: "Import data" }).click();
  await page.getByRole("dialog", { name: "Settings" }).getByRole("region", { name: "Data migration" }).waitFor();
  await page.waitForURL(/\/config\/migrations$/);
  assert(!paths.some(path => path.startsWith("POST /v1/migrations")));
  await checkImport(page, settings, shot);
  await page.keyboard.press("Escape");
  await page.waitForURL(/\/work$/);
  console.log("01 · Import alert, readable buttons, Escape, Later, reopen and Settings passed");
}

async function checkNewChat(page) {
  const editor = page.getByRole("textbox", { name: "Message", exact: true });
  const context = page.getByRole("combobox", { name: "Choose chat context" });
  await editor.waitFor();
  await page.getByRole("button", { name: "Approval mode: Ask for approval" }).waitFor();
  assert.equal(await context.inputValue(), "Personal");
  assert.equal(await page.locator(".desktop-work-starters button").count(), 4);
  assert.equal(await page.getByRole("button", { name: "Dictate message" }).count(), 1);
  await shot(page, "03-long-history");
  const win = await desktop.browserWindow(page);
  await win.evaluate(window => window.setContentSize(730, 560));
  await page.waitForFunction(() => window.innerWidth === 730);
  await page.getByRole("button", { name: "Open menu" }).click();
  await page.getByRole("button", { name: "Close menu", exact: true }).first().click();
  assert(await editor.evaluate(el => {
    const rect = el.getBoundingClientRect();
    return rect.y > 0 && rect.bottom < innerHeight && rect.width > 100;
  }), "Work composer is outside the minimum window");
  await win.evaluate(window => window.setContentSize(1360, 880));
  await page.waitForFunction(() => window.innerWidth === 1360);
  await page.getByRole("button", { name: "Dictate message" }).click();
  await page.getByRole("button", { name: "Stop recording" }).click();
  await editor.getByText("Voice draft").waitFor();
  await editor.fill("Personal draft");
  await editor.press("Shift+Enter");
  await page.keyboard.type("Second line");
  await context.click();
  await context.fill("Launch");
  await page.getByRole("option", { name: "Product Launch" }).click();
  await page.waitForFunction(() => document.querySelector(".desktop-greeting-title input")?.value === "Product Launch");
  assert.equal(await editor.innerText(), "");
  await context.click();
  await page.getByRole("option", { name: "Personal" }).click();
  await editor.getByText("Second line", { exact: false }).first().waitFor();
  await context.click();
  await page.getByRole("option", { name: "Product Launch" }).click();
  await page.getByRole("button", { name: "Composer options" }).click();
  await page.getByRole("menuitemradio", { name: "Plan", exact: true }).click();
  await page.getByRole("button", { name: /Select chat model/ }).click();
  await page.getByRole("textbox", { name: "Search models" }).fill("fast");
  await page.getByRole("button", { name: "Demo Fast", exact: true }).click();
  const effort = page.getByRole("slider", { name: "Reasoning effort" });
  await effort.press("ArrowRight");
  assert.equal(await effort.getAttribute("aria-valuetext"), "Low");
  await shot(page, "parity-model-picker");
  await page.keyboard.press("Escape");
  await page.getByRole("button", { name: "Approval mode: Ask for approval" }).click();
  await shot(page, "07-approval");
  const menu = page.getByRole("menu", { name: "Chat approval mode" });
  assert(await menu.getByRole("menuitemradio").evaluateAll(items => items.length === 3 && items.every(el => {
    const { left, right, y, height } = el.getBoundingClientRect();
    return [left + 6, right - 6].every(x => el.contains(document.elementFromPoint(x, y + height / 2)));
  })), "Approval actions are obscured");
  await page.keyboard.press("Escape");
  assert(!paths.some(path => path.startsWith("POST ") && path.endsWith("/sessions")));
  await page.getByRole("button", { name: "Explore and understand code" }).click();
  assert.match(await editor.innerText(), /Explore this project/);
  await shot(page, "06-draft");
  await Promise.all([
    page.waitForResponse(response => response.url().endsWith("/messages")),
    page.getByRole("button", { name: "Send message" }).click()
  ]);
  await page.getByRole("tabpanel", { name: "New chat" }).waitFor();
  assert.equal(await page.getByRole("tablist", { name: "Open chats" }).count(), 0);
  assert.equal(sent.length, 1);
  assert.equal(sent[0].body.content, "Explore this project and explain how it is structured.");
  assert.equal(sent[0].body.selectedModel, "demo/fast");
  assert.equal(sent[0].body.reasoningEffort, "low");
  assert.equal(sent[0].body.mode, "plan");
  assert.equal(sessions[0].projectId, "product-launch");
  assert.equal(sent[0].path, "/v1/agents/avery/sessions/" + sessions[0].id + "/messages");
  console.log("02 · Project picker, four starter actions and a single send to the intended session passed");
  failNextMessage = true;
  await editor.fill("Keep me for retry");
  await editor.press("Enter");
  await page.getByText("Could not send this message.", { exact: false }).waitFor();
  assert.equal(await editor.innerText(), "Keep me for retry");
  await editor.press("Enter");
  await page.getByText("Could not send this message.", { exact: false }).waitFor({ state: "hidden" });
  assert.equal(sessions.length, 37);
  console.log("06–07 · Isolated drafts, line breaks, approval picker, model, mode, failed send and retry passed");
}

async function checkSidebar(page) {
  const sidebar = page.getByRole("navigation", { name: "Main navigation" });
  const action = (name) => sidebar.getByRole("button", { name, exact: true });
  await sidebar.locator(".desktop-sidebar-new-chat").click();
  assert.equal(await sidebar.locator(".desktop-recent-title").count(), sessions.length);
  await sidebar.getByLabel("Chat list options").click();
  await action("Group by project").click();
  await sidebar.locator(".desktop-project-row").first().waitFor();
  assert.equal(await sidebar.locator(".desktop-project-row").count(), projects.length);
  await shot(page, "03-projects");
  await sidebar.getByLabel("Chat list options").click();
  await action("All chats").click();
  await action("Show as cards").click();
  await action("Show as list").click();
  await page.getByRole("button", { name: "Collapse sidebar" }).click();
  await page.waitForFunction(() => document.querySelector(".desktop-sidebar").offsetWidth < 70);
  await page.getByRole("button", { name: "Expand sidebar" }).click();
  await action("Launch checklist").click();
  await page.getByRole("tabpanel", { name: "Launch checklist" }).waitFor();
  await page.getByText("Check the release notes.", { exact: true }).waitFor();
  await page.getByText("release checklist", { exact: true }).waitFor();
  await page.locator("pre").filter({ hasText: "npm run build" }).first().waitFor();
  await shot(page, "08-conversation");
  await page.getByRole("button", { name: "Open settings" }).click();
  await page.getByRole("dialog", { name: "Settings" }).waitFor();
  await page.keyboard.press("Escape");
  await page.getByRole("button", { name: "Search all messages and projects" }).click();
  await page.getByRole("searchbox", { name: "Search all messages and tool output" }).fill("checklist");
  await page.locator(".text-search-hit").first().click();
  await shot(page, "10-result");
  await page.getByRole("button", { name: /Open chat/ }).click();
  await page.getByRole("tabpanel", { name: "Launch checklist" }).waitFor();
  await page.locator(".desktop-sidebar-new-chat").click();
  sendNotification(JSON.stringify({
    id: "finished-task", type: "task_completed", title: "Ready for review", message: "Open the checklist",
    metadata: { agentId: "avery", sessionId: "session-0" }
  }));
  await page.locator(".notif-bell-badge").waitFor();
  await page.getByRole("button", { name: "Notifications", exact: true }).click();
  await shot(page, "11-notifications");
  await page.locator(".notif-item").filter({ hasText: "Ready for review" }).click();
  await page.getByRole("tabpanel", { name: "Launch checklist" }).waitFor();
  await page.keyboard.press("Escape");
  await page.waitForURL(/\/work$/);
  await page.getByRole("button", { name: "Notifications", exact: true }).click();
  await page.locator(".notif-dropdown").waitFor();
  await shot(page, "04-notifications");
  await page.getByRole("button", { name: "Notifications", exact: true }).click();
  await page.getByRole("button", { name: "Side panel" }).click();
  await page.getByRole("complementary", { name: "Browser panel" }).waitFor();
  await page.getByRole("button", { name: "Close Work panel" }).click();
  await page.getByRole("button", { name: "Search all messages and projects" }).click();
  await page.getByRole("searchbox", { name: "Search all messages and tool output" }).waitFor();
  await shot(page, "10-search");
  await page.keyboard.press("Escape");
  console.log("03–04 · Agents, recents, 36 projects, sidebar controls, notifications, tools and search passed");
}

async function checkContext(page) {
  const context = page.getByRole("complementary", { name: "Workspace context" });
  await context.getByRole("progressbar", { name: "Context used" }).waitFor();
  assert.equal(await context.getByRole("progressbar").getAttribute("value"), "55");
  await context.getByLabel("Add source").click();
  await context.getByRole("button", { name: "Attach canvas…" }).click();
  await context.getByRole("dialog").getByRole("button", { name: "Launch board" }).click();
  const attached = context.getByRole("button", { name: "Launch board", exact: true });
  await attached.waitFor();
  assert(paths.includes("PUT /v1/agents/avery/sessions/session-0/workspace"));
  const file = page.waitForEvent("filechooser");
  await context.getByLabel("Add source").click();
  await context.getByRole("button", { name: "Add files…" }).click();
  await (await file).setFiles({ name: "checklist.txt", mimeType: "text/plain", buffer: Buffer.from("Demo") });
  await context.getByText("checklist.txt", { exact: false }).waitFor();
  await shot(page, "05-context");
  await page.locator(".desktop-sidebar-new-chat").click();
  await context.getByText("Current context unknown").waitFor();
  assert.equal(await attached.count(), 0);
  assert.equal(await context.getByText("checklist.txt", { exact: false }).count(), 0);
  console.log("05 · Context, canvas, file and switching to a fresh draft passed");
}

async function checkConversation(page) {
  const sidebar = page.getByRole("navigation", { name: "Main navigation" });
  const open = async (index) => {
    const title = sessions.find(item => item.id === "session-" + index).title;
    await sidebar.getByRole("button", { name: title, exact: true }).click();
    await page.getByRole("tabpanel", { name: title }).waitFor();
  };
  const banner = page.getByRole("region", { name: "Tool approval required" });
  approvals.push(approval("first"), approval("next"));
  await open(0);
  await banner.locator("summary").click();
  await banner.getByText("README.md", { exact: false }).waitFor();
  await shot(page, "09-approval");
  await banner.getByRole("button", { name: "Reject" }).click();
  await banner.getByText("+1 more", { exact: false }).waitFor({ state: "hidden" });
  await banner.getByRole("button", { name: "Approve", exact: true }).click();
  await banner.waitFor({ state: "hidden" });
  assert.equal(decisions[0].path, "/v1/tool-approvals/first/reject");
  assert.equal(decisions[1].body.scope, "once");
  await open(1);
  const plan = page.getByRole("region", { name: "Plan input request" });
  await plan.getByText("Development").click();
  await shot(page, "09-question");
  await plan.getByRole("button", { name: "Submit all answers" }).click();
  await plan.waitFor({ state: "hidden" });
  assert.equal(planAnswer.answers[0].selectedOptionId, "dev");
  await open(2);
  const stop = page.getByRole("button", { name: "Stop", exact: true });
  await stop.waitFor();
  await page.getByRole("status").filter({ hasText: "Thinking…" }).waitFor();
  await shot(page, "07-stop");
  await stop.click();
  await page.getByRole("button", { name: "Dictate message" }).waitFor();
  await page.locator(".desktop-stream-activity").waitFor({ state: "hidden" });
  assert(interrupted);
  console.log("07–09 · Dictation, interrupt, markdown, code, approvals queue and plan question passed");
  await sidebar.locator(".desktop-agent-row").filter({ hasText: "Reviewer" }).click();
  await page.getByRole("tabpanel", { name: "Conversation" }).waitFor();
  await page.locator(".desktop-work-greeting:visible").waitFor();
  await shot(page, "08-agent");
  assert(paths.some(path => path.includes("/review/") && path.endsWith("/long-chat")));
  await page.locator(".desktop-sidebar-new-chat").click();
  approvals.push(approval("from-bell"));
  sendNotification(JSON.stringify({ id: "tool-approval", type: "tool_approval", title: "Review file access",
    message: "Read README.md", metadata: { approvalId: "from-bell", agentId: "avery", sessionId: "session-0" } }));
  await page.locator(".notif-bell-badge").waitFor();
  await page.getByRole("button", { name: "Notifications", exact: true }).click();
  await page.locator(".notif-item").filter({ hasText: "Review file access" }).click();
  await page.getByRole("button", { name: "Allow once" }).waitFor();
  await shot(page, "11-approval");
  await page.getByRole("button", { name: "Allow once" }).click();
  await page.getByRole("button", { name: "Allow once" }).waitFor({ state: "hidden" });
  assert.equal(decisions.at(-1).path, "/v1/tool-approvals/from-bell/approve");
  assert.equal(decisions.at(-1).body.scope, "once");
  console.log("08, 11 · Agent conversation and approving from Notifications passed");
}

async function checkChatActions(page) {
  const chats = page.getByRole("region", { name: "Work chats" });
  const row = chats.getByRole("button", { name: "Launch checklist", exact: true });
  await row.click({ button: "right" });
  await page.getByRole("button", { name: "Pin", exact: true }).click();
  await chats.getByText("Priority", { exact: true }).waitFor();
  await row.click({ button: "right" });
  await page.getByRole("button", { name: "Rename", exact: true }).click();
  await page.getByLabel("Chat title").fill("Release prep");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  const renamed = chats.getByRole("button", { name: "Release prep", exact: true });
  await renamed.click({ button: "right" });
  await shot(page, "12-chat-actions");
  await page.getByRole("button", { name: "Archive chat", exact: true }).click();
  await renamed.waitFor({ state: "hidden" });
  await chats.getByLabel("Chat list options").click();
  await chats.getByRole("button", { name: "Archived chats" }).click();
  await renamed.click({ button: "right" });
  await page.getByRole("button", { name: "Restore chat", exact: true }).click();
  await chats.getByLabel("Chat list options").click();
  await chats.getByRole("button", { name: "All chats", exact: true }).click();
  await renamed.waitFor();
  await chats.getByLabel("Chat list options").click();
  await chats.getByRole("button", { name: "Show chat tabs" }).click();
  const tabs = page.getByRole("tablist", { name: "Open chats" });
  await tabs.getByRole("tab").first().click();
  assert.equal(await tabs.getByRole("tab").first().getAttribute("aria-selected"), "true");
  await shot(page, "12-tabs");
  await chats.getByLabel("Chat list options").click();
  await chats.getByRole("button", { name: "Hide chat tabs" }).click();
  await tabs.waitFor({ state: "hidden" });
  console.log("12 · Pin, rename, archive and restore passed");
}

async function checkTools(page) {
  const menu = page.getByLabel("Workspace tools");
  const tools = page.getByRole("tablist", { name: "Open tools" });
  const open = async name => {
    await menu.click();
    if (name === "Files") await shot(page, "76-tools");
    await page.locator(".desktop-work-tools-menu").getByRole("button", { name, exact: true }).click();
  };
  const close = () => page.getByRole("button", { name: "Close Work panel" }).click();
  await open("Files");
  await page.getByRole("button", { name: "README.md" }).click();
  const file = page.locator(".pft-viewer-body").getByText(/Review the release notes/).first();
  await file.waitFor();
  await page.getByRole("heading", { name: "Project overview" }).waitFor();
  await page.locator(".desktop-file-mode").click();
  await shot(page, "77-source");
  await page.locator(".desktop-file-mode").click();
  const width = page.getByRole("separator", { name: "Panel width" });
  const old = await width.boundingBox();
  await width.press("ArrowRight");
  assert((await width.boundingBox()).x > old.x);
  await shot(page, "77-readme");
  await page.getByRole("button", { name: "Expand Work panel" }).click();
  await shot(page, "76-expanded");
  await page.getByRole("button", { name: "Restore Work panel" }).click();
  await open("Kanban");
  await page.getByText("Verify launch notes", { exact: true }).first().click();
  const taskPanel = page.getByRole("complementary", { name: "Selected task details" });
  await taskPanel.locator(".desktop-task-properties").waitFor();
  await shot(page, "78-task");
  await taskPanel.getByRole("button", { name: "Close task details" }).click();
  await page.locator(".project-kanban-board").waitFor();
  await shot(page, "78-kanban");
  await tools.getByRole("tab", { name: "Files" }).click();
  await file.waitFor();
  await open("Review");
  const review = page.getByTestId("project-source-control-diff-panel");
  await review.locator("textarea").fill("Please check the release notes.");
  await review.getByRole("button", { name: "Add selection as tag" }).click();
  await page.locator(".agent-chat-source-control-compose-tag:visible").waitFor();
  await shot(page, "79-diff");
  await page.getByRole("button", { name: "Remove diff reference", exact: true }).click();
  await close();
  await close();
  await close();
  await tools.waitFor({ state: "hidden" });
  await open("Terminal");
  await page.getByText("Enable the dashboard terminal to run commands here.").waitFor();
  await shot(page, "80-disabled");
  await open("Terminal");
  const editor = page.getByRole("textbox", { name: "Message", exact: true }).first();
  await editor.fill("Main conversation draft");
  await open("Side chat");
  const side = page.getByRole("complementary", { name: "Side chat panel" });
  const input = side.getByRole("textbox", { name: "Message", exact: true });
  await input.fill("Side conversation draft");
  await shot(page, "81-side-chat");
  const previous = sent.length;
  await input.press("Enter");
  await side.getByRole("button", { name: "New side chat" }).waitFor();
  await page.waitForFunction(() => !document.querySelector('[aria-label="New side chat"]').disabled);
  assert.equal(await editor.innerText(), "Main conversation draft");
  assert.equal(sent.length, previous + 1);
  assert.equal(sent.at(-1).body.content, "Side conversation draft");
  assert.notEqual(sent.at(-1).path, sent[0].path);
  assert.equal(sessions[0].projectId, "product-launch");
  await close();
  await editor.fill("");
  // Fixture only. No local devices are queried or captured.
  const preview = (await page.screenshot({ scale: "css" })).toString("base64");
  await desktop.evaluate(({ ipcMain }, png) => {
    ipcMain.removeHandler("dashboard:devices");
    ipcMain.handle("dashboard:devices", (_event, platform, id) => {
      if (id) return { preview: "data:image/png;base64," + png };
      return { devices: platform === "iOS" ? [{ id: "demo", name: "Test simulator", state: "Booted", ready: true }] : [] };
    });
  }, preview);
  await open("Devices");
  await shot(page, "82-devices");
  const pane = page.getByRole("region", { name: "Local devices" });
  await pane.getByRole("button", { name: "Android" }).click();
  await pane.getByText(/No devices found/).waitFor();
  await pane.getByRole("button", { name: "iOS" }).click();
  await pane.getByText("Test simulator", { exact: true }).waitFor();
  await shot(page, "82-list");
  await pane.getByRole("button", { name: "Preview", exact: true }).click();
  await pane.locator("img").waitFor();
  await shot(page, "82-preview");
  await close();
  console.log("76–82 · Tool tabs, resize, files, Kanban, review, terminal, isolated side chat and device preview passed");
}

async function checkOnboarding(page) {
  config.onboarding.completed = false;
  await page.reload();
  const setup = page.locator(".onboarding-panel");
  const next = setup.getByRole("button", { name: "Next", exact: true });
  await setup.getByRole("heading", { name: "Sign-in method" }).waitFor();
  await shot(page, "27-auth");
  await setup.locator(".onboarding-provider-card").filter({ hasText: "Login/password" }).click();
  assert(!await next.isEnabled());
  await setup.locator(".onboarding-provider-card").filter({ hasText: "Token" }).click();
  await next.click();
  await setup.getByRole("heading", { name: "Model provider" }).waitFor();
  await shot(page, "28-providers");
  await setup.locator(".onboarding-provider-card").filter({ hasText: "Ollama" }).click();
  await setup.getByRole("button", { name: "Test connection" }).click();
  await setup.getByText("Connected.", { exact: true }).waitFor();
  await shot(page, "28-test");
  await next.click();
  await setup.getByRole("heading", { name: "First agent" }).waitFor();
  await setup.getByLabel("Agent name", { exact: true }).fill("Pilot");
  await setup.getByLabel("Role", { exact: true }).fill("Project assistant");
  await shot(page, "29-agent");
  await next.click();
  await setup.getByRole("heading", { name: "First message" }).waitFor();
  await setup.getByLabel("Launch prompt").fill("Help me plan the first release.");
  await shot(page, "30-launch");
  await setup.getByRole("button", { name: "Finish setup" }).click();
  await page.getByRole("tabpanel", { name: "Onboarding bootstrap" }).waitFor();
  assert(config.onboarding.completed);
  assert.equal(agents.at(-1).displayName, "Pilot");
  assert.equal(sent.at(-1).body.content, "Help me plan the first release.");
  assert.equal(new URL(page.url()).pathname, "/work");
  console.log("27–30 · Authentication choice, provider check, first agent, first message and opening Work passed");
}

async function checkTerminal(page) {
  config.ui = { dashboardTerminal: { enabled: true } };
  await page.reload();
  await page.locator(".desktop-sidebar").waitFor();
  await page.getByLabel("Workspace tools").click();
  await page.locator(".desktop-work-tools-menu").getByRole("button", { name: "Terminal" }).click();
  await page.locator(".work-terminal-context").getByText(/Connected to/).waitFor();
  await page.getByRole("button", { name: "New Work terminal" }).click();
  const tabs = page.getByRole("tablist", { name: "Work terminal tabs" });
  assert.equal(await tabs.getByRole("tab").count(), 2);
  await tabs.getByRole("tab").first().click();
  await shot(page, "80-terminal");
  await page.getByRole("button", { name: "Hide Work terminal" }).click();
  await tabs.waitFor({ state: "hidden" });
  console.log("80 · Terminal startup, switching tabs and hiding the panel passed");
}

async function checkSections(page) {
  const nav = id => page.getByTestId("sidebar-nav-" + id).click();
  const button = name => page.getByRole("button", { name, exact: true });
  for (const toast of await page.locator(".notif-toast-close").all()) await toast.click().catch(() => {});
  for (const [id, label, expected, number] of [
    ["attention", "Attention", "You’re all caught up", 31],
    ["sites", "Sites", "No sites yet", 32],
    ["pull-requests", "Pull Requests", "No Pull Requests", 33],
    ["scheduled", "Scheduled", "No scheduled tasks", 36],
    ["today", "Today", "No unscheduled tasks.", 35]
  ]) {
    await nav(id);
    const region = page.getByRole("region", { name: label, exact: true });
    await region.getByText(expected, { exact: true }).waitFor();
    await page.getByRole("complementary", { name: "Workspace context" }).getByText("Sources", { exact: true }).waitFor();
    await shot(page, number + "-" + id);
  }
  await page.getByPlaceholder("New task").fill("Review release");
  await page.getByRole("button", { name: "Add", exact: true }).click();
  const item = page.getByRole("checkbox", { name: "Complete Review release" });
  await item.click();
  await page.getByText("Completed inbox tasks", { exact: true }).waitFor();
  assert(await item.isChecked());
  await page.getByRole("button", { name: "Review release", exact: true }).click();
  await page.getByRole("checkbox", { name: "Schedule a time block" }).check();
  await shot(page, "35-editor");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.waitForFunction(() => !document.querySelector("dialog[open]"));
  assert(planner[0].slot.start);
  await shot(page, "35-scheduled");
  findings.push({ id: "check", agentId: "avery", createdAt: now, sessionId: "session-0",
    source: { id: "source", kind: "pull_request", title: "Review the launch plan" },
    reason: "Release checklist updated", evidence: "All checks passed.", nextStep: "Review the changes." });
  await nav("attention");
  await button("Mark read").click();
  await button("Mark read").waitFor({ state: "hidden" });
  await shot(page, "31-finding");
  await button("Dismiss").click();
  await page.getByText("You’re all caught up").waitFor();
  await button("All history").click();
  await button("Discuss with agent").click();
  await page.getByRole("tabpanel", { name: "Release prep" }).waitFor();
  console.log("31 · Attention history, actions, and opening a conversation passed");
  sites.push({ id: "example", slug: "launch", title: "Launch page", path: "/launch", visibility: "private" });
  await nav("sites");
  await page.getByLabel("Search sites").fill("Other");
  await page.getByText("No matching sites").waitFor();
  await page.getByLabel("Search sites").fill("Launch");
  await button("Edit").click();
  await page.getByRole("dialog").getByLabel("Title").fill("Release page");
  await shot(page, "32-edit");
  await button("Save").click();
  await page.getByText("Release page", { exact: true }).waitFor();
  assert.equal(sites[0].visibility, "private");
  await desktop.evaluate(({shell}) => { shell.openExternal = async url => { globalThis.testLaunch = url; }; });
  await Promise.all([
    page.waitForResponse(response => response.url().endsWith("/launch") && response.request().method() === "POST"),
    button("Open in browser ↗").click()
  ]);
  await page.waitForFunction(() => !document.querySelector(".desktop-section-item button:disabled"));
  assert.equal(await desktop.evaluate(() => globalThis.testLaunch), "https://example.test/launch");
  await button("＋ Create").click();
  await page.getByRole("textbox", { name: "Message", exact: true }).getByText(/static website/).waitFor();
  console.log("32 · Search, edit, open a private site and prepare a creation draft passed");
  reviews.push({ id: "23", providerId: "example", title: "Prepare for release", repository: "team/client",
    state: "open", author: "Avery", roles: ["review_requested"], number: 23, url: "https://example.test/pull/23" });
  await nav("pull-requests");
  await button("Authored").click();
  await page.getByText("No Pull Requests").waitFor();
  await button("Reviewing").click();
  await page.getByLabel("Search pull requests").fill("team/client");
  await page.getByText("Looks good.").waitFor();
  await shot(page, "33-reviewing");
  await page.locator(".desktop-section summary").filter({hasText: "Changes"}).click();
  await page.getByText("+Ready", { exact: false }).waitFor();
  await shot(page, "34-changes");
  await button("Open review chat").click();
  await page.getByRole("tabpanel", { name: "Release prep" }).waitFor();
  console.log("33–35 · PR filters, details, diff, review chat, planner actions passed");
  scheduled.push({ id: "daily", agentId: "avery", schedule: "0 9 * * 1-5", command: "Summarize changes",
    channelId: "Release", enabled: true, updatedAt: now });
  await nav("scheduled");
  await page.getByLabel("Search scheduled tasks").fill("changes");
  await button("Pause").click();
  await button("Resume").waitFor();
  assert.equal(scheduled[0].enabled, false);
  await button("Paused").click();
  await shot(page, "36-detail");
  await button("Resume").click();
  await page.getByText("No matching tasks").waitFor();
  await button("All").click();
  await button("＋ Create").click();
  await page.getByRole("heading", { name: "New Automation" }).waitFor();
  await shot(page, "36-create");
  await page.locator(".project-modal").getByRole("button", { name: "Close", exact: true }).click();
  console.log("36 · Schedule search, pause, resume, creation and cancellation passed");
}

async function checkReportedIssues(page) {
  const divider = page.getByRole("separator", { name: "Resize sidebar" });
  const initial = await divider.boundingBox();
  assert(initial);
  await page.mouse.move(initial.x + initial.width / 2, initial.y + 120);
  await page.mouse.down();
  await page.mouse.move(initial.x + 70, initial.y + 120, { steps: 4 });
  await page.mouse.up();
  const resized = await divider.boundingBox();
  assert(resized.x > initial.x + 50);
  await page.getByRole("button", { name: "Collapse sidebar" }).click();
  await divider.waitFor({ state: "hidden" });
  await page.getByRole("button", { name: "Expand sidebar" }).click();
  assert.equal((await divider.boundingBox()).x, resized.x);
  await page.reload();
  await divider.waitFor();
  assert.equal((await divider.boundingBox()).x, resized.x);
  await divider.press("ArrowLeft");
  assert((await divider.boundingBox()).x < resized.x);

  const connected = page.getByRole("button", { name: "Server connection: Connected" });
  await connected.hover();
  await page.getByText("Health check latency", { exact: true }).waitFor();
  await connected.click();
  await shot(page, "parity-connection");
  await page.mouse.move(1, 1);
  await page.getByText("Open event streams", { exact: true }).waitFor();
  healthy = false;
  await page.getByRole("button", { name: "Server connection: Offline" }).waitFor({ timeout: 12000 });
  await page.getByText("parity-check-id", { exact: true }).waitFor();
  healthy = true;
  await connected.waitFor();
  await page.keyboard.press("Escape");
  await page.getByText("Health check latency", { exact: true }).waitFor({ state: "hidden" });

  reviews.push(
    { id: "23", providerId: "example", title: "Prepare for release", repository: "team/client", state: "open",
      roles: ["review_requested"], url: "https://example.test/pull/23" },
    { id: "123", providerId: arcadiaProvider.id, title: "Arcadia review", repository: "arcadia", state: "open",
      roles: ["authored"], url: "https://example.test/review/123" }
  );
  await page.getByTestId("sidebar-nav-pull-requests").click();
  await page.getByRole("button", { name: /Prepare for release/ }).click();
  await page.getByRole("heading", { name: "Release checks" }).waitFor();
  await page.getByRole("listitem").filter({ hasText: "Update the release dashboard." }).waitFor();
  await page.getByText("Review summary", { exact: true }).click();
  await page.getByRole("cell", { name: "Passed" }).waitFor();
  assert.equal(await page.getByText("review metadata", { exact: false }).count(), 0);
  await shot(page, "parity-review-markdown");

  await page.getByRole("button", { name: /Arcadia review/ }).click();
  await page.getByRole("button", { name: "Configure access token" }).click();
  const access = page.getByRole("dialog", { name: "Arcadia access" });
  await access.getByLabel("Access token").fill("fixture-arcanum-token");
  await access.getByRole("button", { name: "Save token" }).click();
  await page.getByText("Arcanum discussion loaded.").waitFor();
  await page.getByRole("button", { name: "Configure Arcadia token" }).click();
  await access.getByText("A token is saved").waitFor();
  await access.getByRole("button", { name: "Remove token" }).click();
  await page.getByRole("button", { name: "Configure access token" }).waitFor();
  console.log("Sidebar drag and persistence, connection recovery, PR Markdown and Arcadia credential workflow passed");
}

async function checkWorkspaceParity(page) {
  workerSessions.push({ ...sessions.find((session) => session.id === "session-0"), id: "worker-failed",
    kind: "long_chat_worker", parentSessionId: "session-0", title: "Verify the release independently" });
  const sidebar = page.getByRole("navigation", { name: "Main navigation" });
  await sidebar.locator(".desktop-sidebar-new-chat").click();
  await sidebar.getByLabel("Chat list options").click();
  await sidebar.getByRole("button", { name: "Group by project", exact: true }).click();
  await sidebar.getByLabel("Chat list options").click();
  await sidebar.getByRole("button", { name: "Refresh chats" }).click();
  const project = sidebar.locator(".desktop-project-row").filter({ has: page.getByRole("button", { name: "Product Launch", exact: true }) });
  await project.locator(".desktop-recent-project-icon").waitFor();
  assert.equal(await project.locator(".desktop-recent-project-icon").innerText(), "rocket_launch");
  assert.match(await project.locator(".desktop-project-machine").innerText(), /127\.0\.0\.1/);
  await project.getByRole("button", { name: "Product Launch", exact: true }).click({ button: "right" });
  const projectActions = page.getByRole("dialog", { name: "Project actions" });
  await projectActions.getByRole("button", { name: "Green" }).click();
  await projectActions.getByRole("button", { name: "Cancel" }).click();
  assert.match(await project.getAttribute("style"), /--sidebar-row-tint/);

  const chat = sidebar.getByRole("button", { name: /Launch checklist/ }).filter({ hasText: "Launch checklist" });
  await sidebar.getByRole("button", { name: "Expand subchats for Launch checklist" }).click();
  const child = sidebar.locator(".desktop-recent-children").getByRole("button", { name: /Verify the release independently/ }).filter({ hasText: "Verify the release independently" });
  await child.getByRole("img", { name: "Failed or interrupted" }).waitFor();
  await chat.getByRole("img", { name: "Completed" }).waitFor();
  await child.click({ button: "right" });
  const chatActions = page.getByRole("dialog", { name: "Chat actions" });
  await chatActions.getByRole("button", { name: "Pink" }).click();
  await chatActions.getByRole("button", { name: "Cancel" }).click();
  assert.match(await child.locator("..").getAttribute("style"), /--sidebar-row-tint/);
  await child.click();
  await page.getByRole("tabpanel", { name: "Verify the release independently" }).waitFor();
  await page.reload();
  await child.waitFor();
  assert.match(await project.getAttribute("style"), /--sidebar-row-tint/);
  assert.match(await child.locator("..").getAttribute("style"), /--sidebar-row-tint/);
  await chat.click();
  const thread = page.getByRole("tabpanel", { name: "Launch checklist" });
  await thread.getByText("release checklist", { exact: true }).waitFor();
  const composer = thread.locator(".agent-chat-compose-sticky-wrap");
  const message = thread.locator(".agent-chat-message.assistant").first();
  const [composerBounds, messageBounds] = await Promise.all([composer.boundingBox(), message.boundingBox()]);
  assert(Math.abs(composerBounds.x + composerBounds.width / 2 - messageBounds.x - messageBounds.width / 2) < 14);
  await shot(page, "workspace-parity-transcript");

  const input = thread.getByRole("textbox", { name: "Message", exact: true });
  for (const [prefix, label] of [["/", "Command suggestions"], ["@", "Session, file and skill suggestions"], ["#", "Task suggestions"]]) {
    await input.fill("");
    await input.pressSequentially(prefix);
    const options = thread.getByRole("listbox", { name: label });
    await options.locator(".desktop-suggestion-icon").first().waitFor();
    const surface = await options.evaluate((element) => {
      const { position, borderRadius, backgroundColor } = getComputedStyle(element);
      return { position, borderRadius, backgroundColor };
    });
    assert.deepEqual(surface, { position: "static", borderRadius: "16px", backgroundColor: "rgb(25, 25, 25)" });
    assert.equal(await options.getByRole("option").first().evaluate((element) => getComputedStyle(element).flexDirection), "row");
    await shot(page, "workspace-parity-" + label.split(" ")[0].replace(",", "").toLowerCase());
    await input.press("Escape");
    await options.waitFor({ state: "hidden" });
  }
  await thread.getByLabel("Change server", { exact: true }).click();
  await thread.getByRole("button", { name: "Connect to another server…" }).waitFor();
  await page.keyboard.press("Escape");
  console.log("Workspace parity · centered transcript, suggestions, worker tree, status dots, icon, machine label, colors and picker passed");
}

async function checkInspector(page) {
  contextInputTokens = 1640;
  const session = { id: "inspector-session", agentId: "avery", projectId: projects[0].id,
    title: "Check inspector workers", kind: "long_chat", createdAt: now, updatedAt: now, messageCount: 0 };
  sessions.unshift(session);
  workerSessions.push({ ...session, id: "inspector-task-worker", title: "Verify the build", parentSessionId: session.id, kind: "long_chat_worker" },
    { ...session, id: "inspector-delegate", title: "Read the notes", parentSessionId: session.id, kind: "worker" });
  inspectorConversation = { assignments: [{ id: "check", title: "Inspect workers", tasks: [{ id: "inspector-task", title: "Verify the build",
    attempts: [{ id: "first", number: 1, status: "failed", sessionId: "inspector-task-worker" }] }] }] };

  const nav = page.getByRole("navigation", { name: "Main navigation" });
  await nav.locator(".desktop-sidebar-new-chat").click();
  await nav.getByLabel("Chat list options").click();
  await nav.getByRole("button", { name: "Refresh chats" }).click();
  await nav.getByRole("button", { name: "Check inspector workers", exact: true }).click();
  const inspector = page.getByRole("complementary", { name: "Workspace context" });
  const chat = page.getByRole("tabpanel", { name: "Check inspector workers" });
  await inspector.getByRole("progressbar", { name: "Context used" }).waitFor();
  const bar = inspector.getByRole("progressbar", { name: "Context used" });
  assert.equal(await bar.getAttribute("value"), "82");
  assert.equal(await bar.getAttribute("aria-valuetext"), "82%, 1,640 of 2,000 tokens");
  assert.equal(await bar.locator("..").getAttribute("data-tone"), "warning");
  assert.equal(await bar.evaluate((node) => getComputedStyle(node).height), "8px");
  await chat.getByRole("img", { name: /Context usage: 82%/ }).waitFor();
  const path = projects[0].directoryPaths[0];
  const repository = inspector.getByText(path, { exact: true });
  assert.equal(await repository.getAttribute("title"), path);
  assert.equal(await repository.evaluate((node) => getComputedStyle(node).textOverflow), "ellipsis");

  const workers = inspector.getByRole("region", { name: "Worker activity" });
  await workers.getByRole("button", { name: /Workers · 2/ }).click();
  assert.equal(await chat.getByRole("region", { name: "Worker activity" }).count(), 0);
  assert.equal(await chat.getByTestId("chat-worker-card").count(), 0);
  await workers.getByRole("button", { name: /Read the notes/ }).click();
  await chat.getByTestId("agent-chat-subagent-panel").getByText("Read the notes", { exact: true }).waitFor();
  await shot(page, "inspector-workers-context");
  await workers.getByRole("button", { name: "Retry", exact: true }).click();
  await workers.getByText("1 active", { exact: true }).waitFor();
  assert(paths.includes("POST /v1/agents/avery/sessions/inspector-session/long-chat/tasks/inspector-task/retry"));

  await (await desktop.browserWindow(page)).evaluate((win) => win.setSize(1000, 780));
  await inspector.getByRole("button", { name: "Workspace details" }).waitFor();
  await workers.waitFor({ state: "hidden" });
  await inspector.getByRole("button", { name: "Workspace details" }).click();
  await workers.waitFor();
  await shot(page, "inspector-narrow");
  await (await desktop.browserWindow(page)).evaluate((win) => win.setSize(1360, 880));

  await nav.locator(".desktop-sidebar-new-chat").click();
  await inspector.getByText("Current context unknown", { exact: true }).waitFor();
  await workers.waitFor({ state: "hidden" });
  console.log("Inspector · native context meter, compact environment, worker placement, open and retry, and narrow layout passed");
}

async function checkKanban(page) {
  projects[0].tasks.push({ id: "PRODUCT-LAUNCH-2", title: "Prepare the installer", description: "Check the signed build and update the release notes.",
    status: "backlog", priority: "high", createdAt: now, updatedAt: now },
  { id: "PRODUCT-LAUNCH-3", title: "Approve the design", status: "done", priority: "low", createdAt: now, updatedAt: now });
  const sidebar = page.getByRole("navigation", { name: "Main navigation" });
  await sidebar.getByLabel("Chat list options").click();
  await sidebar.getByRole("button", { name: "Group by project", exact: true }).click();
  await sidebar.getByRole("button", { name: "Product Launch", exact: true }).click();
  await page.getByRole("button", { name: "Toggle workspace context" }).click();
  await page.getByRole("button", { name: "Collapse sidebar" }).click();
  const board = page.locator(".desktop-kanban-layout");
  const columns = board.locator(".project-kanban-board .project-kanban-column-head");
  await columns.first().waitFor();
  const caps = await columns.evaluateAll((elements) => elements.map((header) => {
    const style = getComputedStyle(header);
    return [style.getPropertyValue("--kanban-column-color").trim(), style.backgroundColor];
  }));
  assert.equal(caps.length, 5);
  assert.equal(new Set(caps.map(([tone]) => tone)).size, 5);
  assert.equal(new Set(caps.map(([, background]) => background)).size, 5);
  const filter = board.getByRole("searchbox", { name: "Filter tasks" });
  await page.keyboard.press("/");
  assert(await filter.evaluate(input => input === document.activeElement));
  await filter.fill("Verify");
  const first = board.getByRole("button", { name: /Verify launch notes/ });
  await first.waitFor();
  await shot(page, "kanban-filtered");
  await first.press("Enter");
  const panel = page.getByRole("complementary", { name: "Selected task details" });
  await panel.waitFor();
  assert(await board.locator(".project-kanban-board").isVisible());
  assert.equal(await panel.getByRole("textbox", { name: "Task title" }).inputValue(), "Verify launch notes");
  assert.equal(await first.getAttribute("aria-expanded"), "true");
  assert.equal(await filter.inputValue(), "Verify");
  assert.equal(await panel.evaluate((element) => document.activeElement === element), true);
  await page.keyboard.press("Escape");
  await panel.waitFor({ state: "hidden" });
  assert.equal(await first.evaluate((element) => document.activeElement === element), true);

  const listMode = board.getByRole("button", { name: "List view" });
  await listMode.click();
  assert.equal(await listMode.getAttribute("aria-pressed"), "true");
  assert.equal(await filter.inputValue(), "Verify");
  const todo = board.getByRole("button", { name: "To Do 1", exact: true });
  await todo.click();
  assert.equal(await todo.getAttribute("aria-expanded"), "false");
  assert.equal(await first.isVisible(), false);
  await todo.press("Space");
  await first.waitFor();
  await filter.clear();
  const listBounds = await board.locator(".project-kanban-board").boundingBox();
  const rowBounds = await first.boundingBox();
  assert(rowBounds.width > listBounds.width * .9, "List rows should span the board");
  assert(rowBounds.height < 80, "Short titles should fit a compact row");
  await shot(page, "task-list");
  await first.click();
  await panel.waitFor();
  await board.getByRole("button", { name: "Board view" }).click();
  assert.equal(await panel.getByRole("textbox", { name: "Task title" }).inputValue(), "Verify launch notes");
  await panel.getByRole("button", { name: "Close task details" }).click();
  const done = board.getByRole("button", { name: "Done 1", exact: true });
  await done.click();
  assert.equal(await board.getByText("Approve the design", { exact: true }).isVisible(), false);
  assert((await done.boundingBox()).width < 60, "Collapsed lanes should release their width");
  await shot(page, "kanban-folded");
  await done.click();
  await shot(page, "kanban-board");
  await board.getByRole("button", { name: /Prepare the installer/ }).click();
  await panel.getByRole("textbox", { name: "Task title" }).waitFor();
  assert.equal(await panel.getByRole("textbox", { name: "Task title" }).inputValue(), "Prepare the installer");
  assert.equal(await board.locator(".project-kanban-pane").getByRole("region", { name: "Task responsibilities" }).count(), 0);
  await panel.getByText("Stage responsibilities", { exact: true }).click();
  await panel.getByRole("region", { name: "Task responsibilities" }).waitFor();
  await panel.getByText("Stage responsibilities", { exact: true }).click();
  await panel.locator(".td-main").evaluate((scroller) => { scroller.scrollTop = scroller.scrollHeight; });
  const closeAtBottom = await panel.getByRole("button", { name: "Close task details" }).boundingBox();
  const stickyPanelTop = (await panel.boundingBox()).y;
  assert(closeAtBottom.y >= stickyPanelTop && closeAtBottom.y < stickyPanelTop + 55);
  await panel.locator(".td-main").evaluate((scroller) => { scroller.scrollTop = 0; });
  await shot(page, "kanban-task-panel");
  await (await desktop.browserWindow(page)).evaluate((window) => window.setSize(800, 740));
  await page.waitForFunction(() => window.innerWidth <= 820);
  assert.equal(await panel.evaluate((element) => getComputedStyle(element).position), "absolute");
  const [panelBox, boardBox] = await Promise.all([panel.boundingBox(), board.boundingBox()]);
  assert(panelBox.x >= boardBox.x && panelBox.x + panelBox.width <= boardBox.x + boardBox.width);
  await shot(page, "kanban-task-panel-compact");
  await panel.getByRole("button", { name: "Open task fullscreen" }).click();
  await panel.waitFor({ state: "hidden" });
  await page.locator(".td-page--full-view").getByRole("textbox", { name: "Task title" }).waitFor();
  const full = page.locator(".td-page--full-view");
  await full.getByRole("button", { name: "Close task details" }).click();
  await board.locator(".project-kanban-board").waitFor();

  await (await desktop.browserWindow(page)).evaluate((window) => window.setSize(1360, 880));
  await page.getByRole("button", { name: "Toggle workspace context" }).click();
  const projectInspector = page.locator(".desktop-workspace-layout .desktop-work-inspector");
  const sections = page.getByRole("navigation", { name: "Project sections" });
  await sections.getByRole("button", { name: "Automation", exact: true }).click();
  const starters = page.getByRole("region", { name: "Trigger templates" });
  await starters.waitFor();
  await shot(page, "automation-starters");
  for (const [category, name, label, value] of [
    ["Schedule", "Weekday mornings", "Cron schedule", "0 9 * * 1-5"],
    ["Schedule", "Weekly check", "Cron schedule", "0 9 * * 1"],
    ["GitHub", "Pull request updates", "Actions", "opened, synchronize"],
    ["GitHub", "Changes requested", "Review states", "changes_requested"],
    ["Webhook", "External event", "Secret ID", ""]
  ]) {
    await starters.getByRole("button", { name: category, exact: true }).click();
    assert.equal(await starters.locator(".automation-starter-list button").count(), category === "Webhook" ? 1 : 2);
    await starters.getByRole("button", { name: new RegExp(name) }).click();
    const editor = page.getByRole("dialog", { name: "New Automation" });
    assert.equal(await editor.getByLabel(label, { exact: true }).inputValue(), value);
    await page.keyboard.press("Escape");
    await editor.waitFor({ state: "hidden" });
  }
  await starters.getByRole("button", { name: "All", exact: true }).click();
  assert.equal(await starters.locator(".automation-starter-list button").count(), 5);
  assert(!paths.includes("POST /v1/projects/product-launch/automations"));
  await starters.getByRole("button", { name: /Weekday mornings/ }).click();
  const editor = page.getByRole("dialog", { name: "New Automation" });
  await editor.getByLabel("Repository", { exact: true }).fill("example/project");
  await editor.getByRole("button", { name: "Create", exact: true }).click();
  await page.getByRole("heading", { name: "Weekday mornings" }).waitFor();
  assert.equal(automations.length, 1);
  assert.equal(automations[0].workflowId, "check");
  assert.deepEqual(automations[0].trigger, { type: "cron", config: { schedule: "0 9 * * 1-5" } });
  await sections.getByRole("button", { name: "Kanban", exact: true }).click();
  await projectInspector.getByLabel("Workspace tools", { exact: true }).click();
  await projectInspector.locator(".desktop-work-tools-menu").getByRole("button", { name: "Kanban", exact: true }).click();
  const dock = page.getByRole("complementary", { name: "Kanban panel" });
  await dock.getByRole("button", { name: "List view" }).click();
  const dockBoard = dock.locator(".project-kanban-board");
  assert(await dockBoard.evaluate(element => element.scrollWidth <= element.clientWidth));
  await shot(page, "task-list-dock");
  await dock.getByRole("button", { name: /Verify launch notes/ }).click();
  const dockPanel = dock.getByRole("complementary", { name: "Selected task details" });
  await dockPanel.getByRole("textbox", { name: "Task title" }).waitFor();
  assert.equal(await dockPanel.getByRole("textbox", { name: "Task title" }).inputValue(), "Verify launch notes");
  await dockPanel.getByRole("button", { name: "Close task details" }).click();
  await dock.locator(".project-kanban-board").waitFor();
  console.log("Board and list, folding, search, task details, compact layout, Work dock and automation starters passed");
}

async function checkDockAndLaunch(page, endpoint) {
  const sidebar = page.getByRole("navigation", { name: "Main navigation" });
  await sidebar.locator(".desktop-recent-title").filter({ hasText: "Launch checklist" }).click();
  await page.getByRole("tabpanel", { name: "Launch checklist" }).waitFor();
  await page.getByTestId("sidebar-nav-today").click();
  const today = page.getByRole("heading", { name: "Today", exact: true });
  await today.waitFor();
  const side = page.getByRole("button", { name: "Side panel", exact: true });
  await side.click();
  const dock = page.getByRole("complementary", { name: "Browser panel" });
  await dock.getByRole("heading", { name: "Tools", exact: true }).waitFor();
  const workspace = page.getByRole("complementary", { name: "Workspace context" });
  await workspace.getByRole("heading", { name: "Environment" }).waitFor();
  assert(await today.isVisible());
  await shot(page, "dock-today-start");
  const address = dock.getByRole("textbox", { name: "Search or enter address" });
  await address.fill(endpoint + "/workspace-demo");
  await address.press("Enter");
  const tabs = page.getByRole("tablist", { name: "Open tools" });
  await tabs.getByRole("tab", { name: "Dock sample website" }).waitFor();
  const isolated = await desktop.evaluate(async ({ BrowserWindow }) => {
    const windows = BrowserWindow.getAllWindows();
    const view = windows[0]?.contentView.children.find((item) => item.webContents?.getURL().endsWith("/workspace-demo"));
    return windows.length === 1 && view?.getVisible() && view.webContents.executeJavaScript(
      "document.title === 'Dock sample website' && !window.sloppyDesktop && !window.sloppyBrowser && !window.require"
    );
  });
  assert.equal(isolated, true);
  await page.locator(".desktop-page-toolbar").getByRole("button", { name: "Work", exact: true }).click();
  await page.waitForURL(/\/work$/);
  await tabs.getByRole("tab", { name: "Dock sample website", selected: true }).waitFor();
  await page.getByTestId("sidebar-nav-today").click();
  await today.waitFor();
  await tabs.getByRole("tab", { name: "Dock sample website", selected: true }).waitFor();
  await side.click();
  await dock.waitFor({ state: "hidden" });
  await side.click();
  await tabs.getByRole("tab", { name: "Dock sample website", selected: true }).waitFor();
  await dock.getByRole("button", { name: "New browser tab" }).click();
  await tabs.getByRole("tab", { name: "New tab", selected: true }).waitFor();
  await dock.getByRole("button", { name: "Files", exact: true }).click();
  await page.getByRole("complementary", { name: "Files panel" }).getByRole("button", { name: "README.md" }).waitFor();
  assert(await today.isVisible());

  const run = page.getByRole("button", { name: "Run", exact: true });
  await run.click();
  await tabs.getByRole("tab", { name: "Launch sample website", selected: true }).waitFor();
  assert(paths.includes("POST /v1/agents/avery/sessions/session-0/launch/configurations/preview-target/start"));
  await page.getByRole("button", { name: "Launch options" }).click();
  await page.getByRole("button", { name: "Launch logs" }).click();
  await page.getByText("Preview ready", { exact: true }).waitFor();
  await page.keyboard.press("Escape");
  await page.getByRole("button", { name: "Stop launch" }).click();
  await run.waitFor();
  assert(paths.includes("POST /v1/agents/avery/sessions/session-0/launch/runs/preview-run/stop"));
  await tabs.getByRole("tab", { name: "Dock sample website" }).click();
  await tabs.getByRole("tab", { name: "Dock sample website", selected: true }).waitFor();
  assert(await today.isVisible());
  await shot(page, "dock-today-running-tab");
  for (const name of ["Launch sample website", "Dock sample website", "Files", "New tab"]) {
    await tabs.getByRole("button", { name: `Close ${name}`, exact: true }).click();
  }
  await tabs.waitFor({ state: "hidden" });
  await side.click();
  await tabs.getByRole("tab", { name: "New tab", selected: true }).waitFor();
  assert.equal(await tabs.getByRole("tab").count(), 1);
  await page.keyboard.press(process.platform === "darwin" ? "Meta+w" : "Control+w");
  await tabs.waitFor({ state: "hidden" });
  console.log("Workspace dock and Play · Today stays open, sandboxed browsing, tab retention, tools, Core launch, preview, logs and stop passed");
}

async function checkDesktopPolish(page) {
  history.splice(history.length - 1, 0, {
    id: "checklist", type: "build_progress", createdAt: now,
    buildProgress: { title: "Release tasks", items: [{ id: "check", title: "Verify the package", status: "done",
      definitionOfDone: "Check the release notes.", details: "Package verified." }] }
  }, {
    id: "system-note", type: "message", createdAt: now,
    message: { role: "system", segments: [{ kind: "text", text: "The workspace was refreshed." }] }
  });
  history.at(-1).message.segments[0].text += "\n\n| Check | Result |\n| --- | --- |\n| Build | Passed |";
  const nav = page.getByRole("navigation", { name: "Main navigation" });
  await nav.locator(".desktop-recent-title").filter({ hasText: "Launch checklist" }).click();
  const chat = page.getByRole("tabpanel", { name: "Launch checklist" });
  const workspace = page.getByRole("complementary", { name: "Workspace context" });
  const todos = workspace.getByRole("region", { name: "Todos", exact: true });
  await todos.getByText("Verify the package", { exact: true }).waitFor();
  assert.equal(await chat.getByText("Verify the package", { exact: true }).count(), 0);
  const group = chat.getByRole("button", { name: "Ran 1 tool", exact: true });
  await group.waitFor();
  assert.equal(await chat.getByText("Tool call: files.read", { exact: true }).count(), 0);
  await group.click();
  await chat.getByText("Tool call: files.read", { exact: true }).waitFor();
  await chat.getByText("Tool result: files.read", { exact: true }).waitFor();
  await chat.getByRole("button", { name: /System message/ }).click();
  await chat.getByText("The workspace was refreshed.", { exact: true }).waitFor();
  await group.click();
  await chat.getByText("Tool result: files.read", { exact: true }).waitFor({ state: "hidden" });
  const table = chat.getByRole("table");
  assert(Number.parseFloat(await table.evaluate((element) => getComputedStyle(element).borderTopLeftRadius)) >= 8);
  await shot(page, "chat-activity-and-todos");

  await chat.getByRole("button", { name: "Approval mode: Ask for approval" }).click();
  const approval = chat.getByRole("menu", { name: "Chat approval mode" });
  assert(Number.parseFloat(await approval.evaluate((element) => getComputedStyle(element).borderTopLeftRadius)) >= 8);
  await page.keyboard.press("Escape");
  await page.getByRole("button", { name: "Open settings", exact: true }).click();
  const settingsDialog = page.getByRole("dialog", { name: "Settings", exact: true });
  await settingsDialog.getByRole("searchbox", { name: "Search settings" }).fill("UI");
  await settingsDialog.locator('[data-settings-id="ui"]').click();
  const failurePolicy = settingsDialog.getByRole("group", { name: "Failure Policy" });
  const option = failurePolicy.getByRole("button", { name: "Block on failure" });
  await option.scrollIntoViewIfNeeded();
  const style = await option.evaluate((element) => {
    const style = getComputedStyle(element);
    return { radius: parseFloat(style.borderTopLeftRadius), height: element.getBoundingClientRect().height, direction: style.flexDirection };
  });
  assert(style.radius >= 9 && style.height < 80 && style.direction === "row");
  assert.equal(await option.getAttribute("aria-pressed"), "true");
  await shot(page, "rounded-settings");
  console.log("Desktop polish · collapsed system activity, inspectable details, sidebar todos, rounded tables, popup and Settings controls passed");
}

let desktop;
try {
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  const endpoint = "http://127.0.0.1:" + server.address().port;
  const executablePath = process.env.SLOPPY_TEST_EXECUTABLE;
  desktop = await electron.launch({
    executablePath: executablePath || electronBinary,
    args: [...(executablePath ? [] : [appRoot]), "--user-data-dir=" + profile],
    cwd: appRoot, timeout: 20000
  });
  const welcome = await desktop.firstWindow();
  await desktop.context().addInitScript(() => {
    Object.defineProperty(navigator, "mediaDevices", { configurable: true, value: {
      getUserMedia: async () => ({ getTracks: () => [{ stop() {} }] })
    } });
    window.MediaRecorder = class {
      static isTypeSupported() { return true; }
      state = "inactive";
      mimeType = "audio/webm";
      start() { this.state = "recording"; }
      stop() {
        this.state = "inactive";
        this.ondataavailable?.({ data: new Blob(["fixture"], { type: this.mimeType }) });
        this.onstop?.();
      }
    };
  });
  await desktop.context().routeWebSocket(/\/v1\/notifications\/ws/, (socket) => {
    sendNotification = (message) => socket.send(message);
  });
  await desktop.context().routeWebSocket(/\/v1\/dashboard\/terminal\/ws/, (socket) => {
    socket.onMessage(message => {
      const value = JSON.parse(String(message));
      if (value.type === "auth") socket.send(JSON.stringify({ type: "authenticated" }));
      if (value.type === "start") {
        socket.send(JSON.stringify({ type: "ready", sessionId: crypto.randomUUID(), cwd: "/demo/product-launch", shell: "zsh" }));
        socket.send(JSON.stringify({ type: "output", data: "Work terminal ready\r\nproduct-launch % " }));
      }
    });
  });
  welcome.setDefaultTimeout(9000);
  await welcome.getByRole("button", { name: /Connect to Sloppy/ }).click();
  await welcome.getByRole("button", { name: /Connect to a self-hosted server/ }).click();
  await welcome.getByLabel("Server address").fill(endpoint);
  const dashboardReady = desktop.waitForEvent("window");
  await welcome.getByRole("button", { name: "Connect", exact: true }).click();
  const page = await dashboardReady;
  page.setDefaultTimeout(9000);
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  await checkMigration(page);
  const settingsOnly = process.argv.includes("--settings");
  const navigationOnly = process.argv.includes("--navigation");
  const parityOnly = process.argv.includes("--parity");
  const workspaceOnly = process.argv.includes("--workspace");
  const inspectorOnly = process.argv.includes("--inspector");
  const kanbanOnly = process.argv.includes("--kanban");
  const dockOnly = process.argv.includes("--dock");
  const polishOnly = process.argv.includes("--polish");
  const activityOnly = process.argv.includes("--activity");
  const targeted = parityOnly || workspaceOnly || inspectorOnly || kanbanOnly || dockOnly || polishOnly || activityOnly;
  if (activityOnly) {
    const sidebar = page.getByRole("navigation", { name: "Main navigation" });
    await sidebar.getByRole("button", { name: sessions[2].title, exact: true }).click();
    const activity = page.getByRole("status").filter({ hasText: "Thinking…" });
    await activity.waitFor();
    await shot(page, "thinking");
    await page.emulateMedia({ reducedMotion: "reduce" });
    assert.equal(await activity.locator(".desktop-stream-matrix").evaluate(element => element.getAnimations().length), 0);
    await page.getByRole("button", { name: "Stop", exact: true }).click();
    await activity.waitFor({ state: "hidden" });
    assert(interrupted);
  } else if (polishOnly) {
    await checkDesktopPolish(page);
  } else if (dockOnly) {
    await checkDockAndLaunch(page, endpoint);
  } else if (kanbanOnly) {
    await checkKanban(page);
  } else if (inspectorOnly) {
    await checkInspector(page);
  } else if (workspaceOnly) {
    await checkWorkspaceParity(page);
  } else if (parityOnly) {
    await checkNewChat(page);
    await checkReportedIssues(page);
    await checkWorkspaceParity(page);
    await checkInspector(page);
    await checkKanban(page);
  } else if (!settingsOnly && !navigationOnly) {
    await checkNewChat(page);
    await checkTools(page);
    await checkSidebar(page);
    await checkContext(page);
    await checkConversation(page);
    await checkChatActions(page);
    await checkSections(page);
    await checkOnboarding(page);
    await checkTerminal(page);
  }
  config.models = [{ title: "Test model", apiKey: "", apiUrl: "", model: "mock:storyboard" }];
  settings.preferences = true;
  if (!navigationOnly && !targeted) await checkSettings(page, settings, shot, settingsOnly ? "Launch checklist" : "Release prep", () => config);
  if (!settingsOnly && !targeted) await checkNavigation(page, desktop, endpoint);
  assert.deepEqual(errors, []);
} catch (error) {
  const last = desktop?.windows().at(-1);
  if (last && !last.isClosed()) await shot(last, "failed").catch(() => {});
  throw error;
} finally {
  await desktop?.close();
  server.closeAllConnections();
  server.close();
  await rm(profile, { recursive: true, force: true });
}
