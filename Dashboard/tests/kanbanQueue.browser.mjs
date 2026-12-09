import assert from "node:assert/strict";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { createServer } from "vite";
import { chromium } from "playwright";

const root = fileURLToPath(new URL("../", import.meta.url));
const harness = await mkdtemp(path.join(root, ".kanban-test-"));
let server;
let browser;
try {
  await writeFile(path.join(harness, "index.html"), '<meta name="viewport" content="width=device-width"><div id="root"></div><script type="module" src="./main.jsx"></script>');
  await writeFile(path.join(harness, "main.jsx"), `import React from "react";
import { createRoot } from "react-dom/client";
import { TaskQueuePanel } from "../src/views/Projects/TaskQueuePanel";
import "../src/styles/index.css";
document.documentElement.dataset.theme = "minimal";
const root = createRoot(document.getElementById("root"));
window.showTask = (id, kind, dirty = false) => root.render(<TaskQueuePanel key={id} task={{id, kind, status:"backlog"}} project={{id:"pilot"}} dirty={dirty} />);
window.showTask("implementation", "execution");`);
  server = await createServer({ root, server: { host: "127.0.0.1", port: 0 } });
  await server.listen();
  const port = server.httpServer.address().port;
  const url = `http://127.0.0.1:${port}`;
  browser = await chromium.launch({ executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE || undefined });
  const page = await browser.newPage({ viewport: { width: 900, height: 420 } });
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  const posts = [];
  const runs = new Map();
  let conflict = true;
  await page.route("**/v1/projects/pilot/tasks/*/queue", async (route) => {
    const request = route.request();
    const id = new URL(request.url()).pathname.split("/").at(-2);
    if (request.method() === "POST") {
      const { intent } = request.postDataJSON();
      posts.push([id, intent]);
      if (id === "goal" && conflict) {
        conflict = false;
        return route.fulfill({ status: 409, json: { error: "kanban_queue_occupied", message: "Another attempt owns the pilot slot." } });
      }
      const run = { id, intent, phase: "queued" };
      runs.set(id, run);
      return route.fulfill({ status: 202, json: run });
    }
    const run = runs.get(id);
    return run ? route.fulfill({ json: run }) : route.fulfill({ status: 404, json: { error: "project_not_found" } });
  });
  await page.goto(`${url}/${path.basename(harness)}/?apiBase=${encodeURIComponent(url)}`);
  const panel = page.getByRole("region", { name: "Kanban queue" });
  const execute = panel.getByRole("button", { name: "Execute", exact: true });
  await page.evaluate(() => window.showTask("implementation", "execution", true));
  await panel.getByText("Save task changes before queueing.").waitFor();
  assert.equal(await execute.isDisabled(), true);
  await page.evaluate(() => window.showTask("implementation", "execution"));
  await execute.focus();
  await execute.press("Enter");
  await panel.getByText("Execute · Queued").waitFor();
  runs.set("implementation", { id: "implementation", intent: "execute", phase: "waiting", reason: "worker_capacity", message: "Waiting for the project's worker slot." });
  await panel.getByText("Worker busy", { exact: false }).waitFor();
  await page.setViewportSize({ width: 375, height: 440 });
  assert.equal(await panel.evaluate((element) => element.scrollWidth <= element.clientWidth + 1), true);
  if (process.env.KANBAN_SCREENSHOT) await panel.screenshot({ path: process.env.KANBAN_SCREENSHOT });
  runs.set("implementation", { id: "implementation", intent: "execute", phase: "completed" });
  await panel.getByText("Execute · Completed").waitFor();
  await page.evaluate(() => window.showTask("goal", "planning"));
  assert.equal(await execute.count(), 0);
  const decompose = panel.getByRole("button", { name: "Decompose", exact: true });
  await decompose.click();
  await panel.getByRole("alert").getByText("Another attempt owns the pilot slot.", { exact: false }).waitFor();
  await decompose.click();
  await panel.getByText("Decompose · Queued").waitFor();
  await page.evaluate(() => window.showTask("implementation", "execution"));
  await panel.getByText("Execute · Completed").waitFor();
  assert.deepEqual(posts, [["implementation", "execute"], ["goal", "decompose"], ["goal", "decompose"]]);
  assert.deepEqual(errors, []);
  console.log("Kanban queue: keyboard execution, dirty guard, polling, narrow layout, decomposition, server conflict and persisted status passed.");
} finally {
  await browser?.close();
  await server?.close();
  await rm(harness, { recursive: true, force: true });
}
