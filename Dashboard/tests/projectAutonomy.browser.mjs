import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { preview } from "vite";
import { chromium } from "playwright";

// Run after npm run build. Keep the fixture local and independent of a provider.
const root = fileURLToPath(new URL("../", import.meta.url));
const server = await preview({ root, preview: { host: "127.0.0.1", port: 0 } });
let browser;
try {
  const base = "http://127.0.0.1:" + server.httpServer.address().port;
  browser = await chromium.launch({ channel: process.env.PLAYWRIGHT_CHANNEL || undefined });
  const errors = [];
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  page.on("pageerror", (error) => errors.push(error.message));
  page.setDefaultTimeout(8000);
  const project = {
    id: "demo", name: "Autonomy", automaticTaskPickupEnabled: true,
    autopilotSettings: { enabled: true, defaultAgentId: "builder", maxParallelTasks: 3 },
    tasks: [], channels: [], actors: [], teams: []
  };
  let initiative;
  let savedSettings;
  const routes = {
    "/v1/config": { onboarding: { completed: true } },
    "/v1/auth/challenge": { mode: "token" },
    "/v1/projects": [project],
    "/v1/projects/demo": project,
    "/v1/agents": [{ id: "builder", displayName: "Builder" }],
    "/v1/actors/board": { nodes: [], teams: [], links: [] }
  };
  await page.route("**/config.json", (route) => route.fulfill({ json: { apiBase: base } }));
  await page.route("**/health", (route) => route.fulfill({ json: { status: "ok", pid: 1234 } }));
  await page.route("**/v1/**", async (route) => {
    const request = route.request();
    const path = new URL(request.url()).pathname;
    const method = request.method();
    if (path.endsWith("/changes/stream")) return route.fulfill({ contentType: "text/event-stream", body: "" });
    if (path === "/v1/projects/demo/initiatives" && method === "GET") {
      return route.fulfill({ json: { initiatives: initiative ? [initiative] : [] } });
    }
    if ((path === "/v1/projects/demo/initiatives" && method === "POST")
        || (path === "/v1/projects/demo/initiatives/goal" && method === "PATCH")) {
      initiative = { id: "goal", phase: "executing", ...initiative, ...request.postDataJSON() };
      return route.fulfill({ json: { initiative } });
    }
    if (path === "/v1/projects/demo" && ["PUT", "PATCH"].includes(method)) {
      savedSettings = request.postDataJSON().autopilotSettings;
      project.autopilotSettings = savedSettings;
    }
    return route.fulfill({ json: routes[path] ?? [] });
  });

  await page.goto(base + "/projects/demo/initiatives");
  const button = (name) => page.getByRole("button", { name, exact: true });
  await button("New Initiative").click();
  const form = page.locator(".project-goal-form");
  await form.getByLabel("Title").fill("Reduce waiting");
  await form.getByLabel("Goal").fill("Start queued work as soon as a slot is free.");
  await form.getByLabel("Run autonomously").check();
  await button("Create initiative").click();
  assert.equal(initiative, undefined);
  await form.getByLabel("Success metrics", { exact: false }).fill("Exactly one launch\nNo lost tasks");
  await form.getByLabel("Maximum steps").fill("4");
  await page.setViewportSize({ width: 390, height: 844 });
  assert.equal(await form.evaluate((el) => el.scrollWidth <= el.clientWidth + 1), true);
  await button("Create initiative").click();
  await button("Pause new work").waitFor();
  assert.deepEqual(initiative.successMetrics, ["Exactly one launch", "No lost tasks"]);
  assert.equal(initiative.metadata["sloppy.goalStepLimit"], "4");
  await button("Pause new work").click();
  await button("Resume new work").waitFor();
  assert.equal(initiative.metadata["sloppy.goalMode"], "paused");
  await button("Resume new work").click();
  await button("Pause new work").waitFor();
  assert.equal(initiative.metadata["sloppy.goalMode"], "enabled");
  await page.setViewportSize({ width: 1440, height: 900 });
  await button("Edit goal").click();
  assert.equal(await form.getByLabel("Maximum steps").inputValue(), "4");
  await form.getByLabel("Maximum steps").fill("5");
  await button("Save changes").click();
  await form.waitFor({ state: "hidden" });
  assert.equal(initiative.metadata["sloppy.goalStepLimit"], "5");

  initiative.phase = "blocked";
  initiative.blocker = "Inspect the saved results.";
  project.tasks = [
    { id: "DEMO-2", title: "Check the first result", status: "done", priority: "medium", initiativeID: "goal" },
    { id: "DEMO-4", title: "Inspect the second export", status: "blocked", priority: "medium", initiativeID: "goal" }
  ];
  initiative.metadata["sloppy.goalBlockedTaskID"] = "DEMO-4";
  // Simulate a missed Kanban event. Goal polling must refresh its tasks without reloading the page.
  await page.getByText("Inspect the saved results.", { exact: true }).waitFor({ timeout: 16000 });
  await page.locator(".project-overview-task").first().waitFor();
  assert.equal(await page.locator(".project-overview-task").count(), 2);
  await page.getByRole("link", { name: "Inspect task DEMO-4" }).click();
  assert.equal(await page.locator(".td-title-input").inputValue(), "Inspect the second export");
  delete initiative.metadata["sloppy.goalBlockedTaskID"];
  delete initiative.blocker;
  project.tasks[1].status = "done";
  initiative.phase = "done";
  initiative.resumePoint = "The exported report meets both criteria.";
  initiative.metadata["sloppy.goalCitations"] = JSON.stringify([
    { metric: 0, taskID: "DEMO-2", resultID: "report1" },
    { metric: 1, taskID: "DEMO-4", resultID: "report2" }
  ]);
  await page.goto(base + "/projects/demo/initiatives");
  await page.getByText("Goal verified").waitFor();
  assert.equal(await page.locator(".project-goal-evidence").count(), 2);
  assert.equal(await button("Pause new work").count(), 0);
  await page.getByRole("link", { name: "View evidence in DEMO-2" }).click();
  assert.equal(await page.locator(".td-title-input").inputValue(), "Check the first result");

  project.tasks.push(
    { id: "DEMO-5", title: "Active", status: "in_progress", claimedAgentId: "builder" },
    { id: "DEMO-6", title: "Finishing", status: "done", claimedAgentId: "builder", dispatch: { phase: "executing" } },
    { id: "DEMO-7", title: "Finished", status: "done", claimedAgentId: "builder", dispatch: { phase: "settled" } },
    { id: "DEMO-8", title: "Cancelled", status: "cancelled", claimedAgentId: "builder", dispatch: { phase: "executing" } }
  );
  await page.goto(base + "/projects/demo/settings");
  await page.getByRole("navigation", { name: "Project settings" }).getByRole("button", { name: "Workers" }).click();
  await page.getByText("Concurrent tasks per agent").click();
  assert.match(await page.locator(".project-agent-limits").innerText(), /builder · 2 active/i);
  await page.locator(".project-agent-limits").getByLabel(/builder/i).fill("0");
  await Promise.all([
    page.waitForRequest((req) => req.url().endsWith("/v1/projects/demo") && ["PATCH", "PUT"].includes(req.method())),
    button("Save").click()
  ]);
  assert.deepEqual(savedSettings.agentTaskLimits, { builder: 0 });
  assert.deepEqual(errors, []);
  console.log("PASS autonomous initiative, metrics, budget, pause/resume and agent limits");
} finally {
  await browser?.close();
  server.httpServer.close();
}
