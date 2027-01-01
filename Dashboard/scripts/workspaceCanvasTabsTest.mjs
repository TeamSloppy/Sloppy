import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright";
import { createServer } from "vite";

const server = await createServer({
  root: fileURLToPath(new URL("..", import.meta.url)),
  server: { host: "127.0.0.1", port: 0 }
});
const projectId = "harbor";
const timestamp = new Date().toISOString();
const workspaces = [];
const documents = new Map();
const changes = [];
let browser;
let providerReady = false;
let generationRequest;
try {
  await server.listen();
  const base = `http://127.0.0.1:${server.httpServer.address().port}`;
  browser = await chromium.launch({
    executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH,
    ...(process.platform === "win32" && !process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH ? { channel: "msedge" } : {})
  });
  const page = await browser.newPage({ viewport: { width: 1440, height: 980 } });
  page.setDefaultTimeout(20000);
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.route("**/config.json", (route) => route.fulfill({ json: { apiBase: base } }));
  await page.route("**/health", (route) => route.fulfill({ json: { status: "ok", pid: 1234 } }));
  await page.route("**/v1/**", async (route) => {
    const request = route.request();
    const url = new URL(request.url());
    const path = url.pathname;
    let data = [];
    if (path === "/v1/config") {
      data = { onboarding: { completed: true } };
    } else if (path === "/v1/agents") {
      data = [{ id: "artist", name: "Artist" }];
    } else if (path === "/v1/providers/image-generation/status") {
      data = { enabled: providerReady, provider: "fal", hasAnyKey: providerReady, model: "fixture",
        models: [{ id: "fixture", title: "Test provider", provider: "fal", maxReferenceImages: 1 }] };
    } else if (path === "/v1/agents/artist/sessions") {
      data = { id: "canvas-session" };
    } else if (path.endsWith("/tools/invoke")) {
      generationRequest = request.postDataJSON();
      data = { ok: true, data: { artifact: { contentUrl: "/v1/artifacts/lighthouse/file" } } };
    } else if (path === "/v1/artifacts/lighthouse/file") {
      return route.fulfill({ contentType: "image/png", body: Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=", "base64") });
    } else if (path === "/v1/workspaces" && request.method() === "POST") {
      const { title, projectId: targetProject } = request.postDataJSON();
      const id = `board-${workspaces.length + 1}`;
      data = { id, title, projectId: targetProject, revision: 0, description: "", updatedAt: timestamp };
      workspaces.push(data);
      documents.set(id, { workspaceId: id, schemaVersion: 1, revision: 0, elements: [], connections: [] });
    } else if (path === "/v1/workspaces") {
      const filter = url.searchParams.get("projectId");
      data = { workspaces: workspaces.filter((workspace) => !filter || workspace.projectId === filter) };
    } else if (path.endsWith("/realtime-ticket")) {
      data = { ticket: "fixture" };
    } else if (path.endsWith("/document")) {
      data = { document: documents.get(path.split("/")[3]), transactions: [] };
    }
    await route.fulfill({ json: data });
  });
  await page.routeWebSocket(/\/v1\/workspaces\/[^/]+\/ws/, (socket) => {
    const id = new URL(socket.url()).pathname.split("/")[3];
    const document = documents.get(id);
    socket.send(JSON.stringify({ kind: "ready", document }));
    socket.onMessage((wireMessage) => {
      const message = JSON.parse(String(wireMessage));
      if (message.kind !== "transaction") return;
      const { id: transactionID, operations } = message.transactionRequest;
      document.revision += 1;
      changes.push({ workspaceId: id, operations });
      for (const { element, connection } of operations) {
        if (connection) { document.connections.push(connection); continue; }
        const index = document.elements.findIndex((item) => item.id === element.id);
        if (index >= 0) document.elements[index] = element;
        else document.elements.push(element);
      }
      const transaction = { id: transactionID, revision: document.revision, operations };
      socket.send(JSON.stringify({ kind: "transaction_committed", transaction }));
    });
  });

  const createBoard = async (trigger, title) => {
    await trigger.click();
    const dialog = page.getByRole("dialog", { name: "New Workspace" });
    await dialog.getByLabel("Name", { exact: true }).fill(title);
    await dialog.getByRole("button", { name: "Create Workspace", exact: true }).click();
    const panel = page.getByRole("tabpanel", { name: title, exact: true });
    await panel.getByText("Live", { exact: true }).waitFor();
    return panel;
  };
  const addNote = async (panel, text) => {
    await panel.getByTestId("workspace-add-text").click();
    await panel.getByText("New element", { exact: true }).first().dblclick();
    await panel.getByRole("textbox", { name: "text content" }).fill(text);
    await panel.getByTestId("workspace-add-text").focus();
    await panel.getByText(text, { exact: true }).first().waitFor();
  };

  await page.goto(`${base}/workspaces?projectId=${projectId}`, { waitUntil: "domcontentloaded", timeout: 90000 });
  const first = await createBoard(page.getByTestId("workspace-create-button"), "Lighthouse");
  await addNote(first, "Light the beacon");
  await first.getByLabel("Card color").fill("#8fd1b5");
  const textNode = first.locator(".react-flow__node").filter({ hasText: "Light the beacon" });
  const resize = await textNode.locator(".react-flow__resize-control.bottom.right.handle").boundingBox();
  assert(resize);
  await page.mouse.move(resize.x + resize.width / 2, resize.y + resize.height / 2);
  await page.mouse.down();
  await page.mouse.move(resize.x + 68, resize.y + 38, { steps: 8 });
  await page.mouse.up();
  await first.evaluate(() => {
    const data = new DataTransfer();
    const bytes = Uint8Array.from(atob("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="), c => c.charCodeAt(0));
    data.items.add(new File([bytes], "reference.png", { type: "image/png" }));
    window.dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, cancelable: true }));
  });
  const imageNode = first.locator(".react-flow__node").filter({ has: page.locator("img") });
  await imageNode.locator("img").waitFor();
  await first.getByText("No image provider is available.", { exact: false }).waitFor();
  assert(await first.getByRole("button", { name: "Generate image" }).isDisabled());
  await first.getByLabel("Image prompt").fill("Lighthouse at dusk");
  await first.getByTestId("workspace-add-text").focus();
  await first.getByRole("button", { name: "Hide inspector" }).click();
  await first.locator(".react-flow__controls-fitview").click();
  await textNode.hover();
  await textNode.locator(".source").hover();
  await page.mouse.down();
  await imageNode.locator(".target").hover();
  await imageNode.locator(".target.connectingto.valid").waitFor();
  await page.mouse.up();
  await first.locator(".react-flow__edge").waitFor({ state: "attached" });
  await first.getByTestId("workspace-add-document").click();
  await first.getByTestId("workspace-add-table").click();
  await first.getByRole("button", { name: "+ Row", exact: true }).click();
  const second = await createBoard(page.getByRole("button", { name: "New canvas" }), "Lighting");
  await addNote(second, "Mark the harbor lights");
  assert.deepEqual(workspaces.map((workspace) => workspace.projectId), [projectId, projectId]);
  assert.equal(await page.getByRole("tab").count(), 2);

  await page.getByRole("tab", { name: "Lighting", exact: true }).focus();
  await page.keyboard.press("ArrowLeft");
  await first.getByText("Light the beacon", { exact: true }).first().waitFor();
  assert.equal(await second.isVisible(), false);
  assert.equal(await first.getByText("Mark the harbor lights", { exact: true }).count(), 0);
  const [download] = await Promise.all([
    page.waitForEvent("download"),
    first.getByRole("button", { name: "Export .canvas file" }).click()
  ]);
  assert.equal(download.suggestedFilename(), "Lighthouse.canvas");
  const exported = JSON.parse(await readFile(await download.path(), "utf8"));
  assert.equal(exported.format, "sloppy.canvas");
  const [idea, reference, brief, table] = exported.document.elements;
  assert.equal(idea.data.text, "Light the beacon");
  assert.equal(idea.style.background, "#8fd1b5");
  assert(idea.bounds.width > 280 && idea.bounds.height > 120);
  assert.equal(reference.data.prompt, "Lighthouse at dusk");
  assert.equal(brief.data.cardType, "document");
  assert.equal(table.data.rows.length, 3);
  assert.equal(exported.document.connections.length, 1);

  await page.getByRole("button", { name: "Close Lighthouse", exact: true }).click();
  await second.getByText("Mark the harbor lights", { exact: true }).first().waitFor();
  await second.getByRole("button", { name: "Back to workspaces" }).click();
  await page.getByTestId("workspace-card-board-1").click();
  await first.getByText("Light the beacon", { exact: true }).first().waitFor();
  assert.deepEqual(documents.get("board-2").elements.map((element) => element.data.text), ["Mark the harbor lights"]);
  await first.locator(".react-flow__edge").waitFor({ state: "attached" });
  providerReady = true;
  await first.getByRole("button", { name: "Show inspector" }).count().then(async count => {
    if (count) await first.getByRole("button", { name: "Show inspector" }).click();
  });
  await first.getByTestId("workspace-layer").filter({ hasText: "image" }).click();
  await first.getByRole("button", { name: "Generate image" }).click();
  await first.getByText("Image ready", { exact: true }).waitFor();
  assert.equal(generationRequest.tool, "images.generate");
  assert.match(generationRequest.arguments.prompt, /Lighthouse at dusk/);
  assert.match(generationRequest.arguments.prompt, /Light the beacon/);
  assert.equal(documents.get("board-1").elements.find(item => item.id === reference.id).data.artifactUrl, "/v1/artifacts/lighthouse/file");
  assert.equal(changes.filter((change) => change.operations.some(({ kind }) => kind === "element.create")).length, 5);
  assert.deepEqual(errors, []);
  console.log("Two boards, four card types, clipboard, resize, color, connections, provider states and in-place image result passed.");
} catch (error) {
  console.error(error);
  process.exitCode = 1;
} finally {
  await browser?.close();
  await server.close();
}
