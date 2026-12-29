import { app, BrowserWindow, ipcMain, Menu, net, protocol, safeStorage, session, shell } from "electron";
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { serveAsset } from "./content.mjs";
import { createBrowserController } from "./browser/controller.mjs";
import { installWorkspaceBrowser } from "./browser/workspace.mjs";
import { createLocalBackend } from "./backend.mjs";
import { deviceInventory } from "./devices.mjs";
import { desktopUpdate, releasesURL } from "./updates.mjs";
import { ConsoleClient, consoleOrigin } from "./console.mjs";
import { createConsoleStore, createDeviceStore } from "./console-store.mjs";
import { BridgeProcess, ManagedInstance } from "./relay.mjs";
import { checkServer, dashboardHost, defaultServer, normalizeServer } from "./server.mjs";

const scheme = "sloppy-desktop";
const connectionHost = "connection";
const connectionURL = `${scheme}://${connectionHost}/`;
const connectionRoot = fileURLToPath(new URL("./connection", import.meta.url));
const browserRoot = fileURLToPath(new URL("./browser", import.meta.url));
const dashboardRoot = fileURLToPath(new URL("../dashboard", import.meta.url));
const helpers = app.isPackaged ? process.resourcesPath : fileURLToPath(new URL("../bin", import.meta.url));
const icon = join(dashboardRoot, "app-icon.png");
const settingsDirectory = app.commandLine.getSwitchValue("user-data-dir") || join(app.getPath("appData"), "Sloppy Electron");
app.setPath("userData", settingsDirectory);
app.setName("Sloppy");

protocol.registerSchemesAsPrivileged([{
  scheme,
  privileges: { standard: true, secure: true, supportFetchAPI: true, corsEnabled: true, stream: true }
}]);

const windowPreferences = {
  nodeIntegration: false,
  contextIsolation: true,
  sandbox: true,
  webviewTag: false
};
const windowChrome = process.platform === "darwin" ? {
  titleBarStyle: "hiddenInset",
  trafficLightPosition: { x: 18, y: 19 }
} : {};

let currentServer = "";
let dashboardWindow = null;
let connectionWindow = null;
let browser;
let pendingRelay;
let currentRelay;
let preferences = validatePreferences();
const preferenceFile = join(settingsDirectory, "preferences.json");

function validatePreferences(input) {
  return {
    engine: ["google", "duckduckgo", "bing"].includes(input?.engine) ? input.engine : "google",
    zoom: [.85, 1, 1.15, 1.3].includes(input?.zoom) ? input.zoom : 1,
    openLinks: input?.openLinks === "sloppy" ? "sloppy" : "system",
    quitOnClose: process.platform !== "darwin" || input?.quitOnClose === true
  };
}
let isConnecting = false;
const loadedServers = new Map();
const devices = deviceInventory();

const clientConfig = JSON.parse(await readFile(join(dashboardRoot, "config.json"), "utf8"));

function clientURL(host) {
  return `${scheme}://${host}/`;
}

function belongsToSurface(rawURL, host) {
  const url = URL.parse(rawURL);
  return url?.protocol === `${scheme}:` && url.host === host;
}

function readConnection(event) {
  const frame = event.senderFrame;
  return connectionWindow && !connectionWindow.isDestroyed() &&
    event.sender === connectionWindow.webContents && frame?.parent === null &&
    belongsToSurface(frame.url, connectionHost) && new URL(frame.url).pathname === "/";
}

function isDashboard(event) {
  const frame = event.senderFrame;
  return Boolean(currentServer && frame?.parent === null && event.sender === dashboardWindow?.webContents &&
    belongsToSurface(frame.url, dashboardHost(currentServer)));
}

function dismissUnusedBrowser() {
  if (!connectionWindow && !dashboardWindow) browser?.dismissHidden();
}

async function respondViaRelay(managed, request, url) {
  const origin = request.headers.get("origin");
  if (request.mode === "navigate" || (origin && origin !== clientURL(url.host).slice(0, -1))) {
    return new Response(null, { status: 403 });
  }
  try {
    const body = request.body ? await request.arrayBuffer() : undefined;
    const response = await managed.request(request.method, url.pathname + url.search, body);
    return new Response([204, 205, 304].includes(response.status) ? null : Buffer.from(response.body, "base64"), {
      status: response.status,
      headers: { "content-type": response.contentType || "application/octet-stream", "cache-control": "no-store",
        "x-content-type-options": "nosniff", "content-security-policy": "default-src 'none'; sandbox" }
    });
  } catch {
    return Response.json({ error: "relay_unavailable" }, { status: 503 });
  }
}

function installRelayHandlers(client) {
  const store = account => createDeviceStore(settingsDirectory, safeStorage, account);
  ipcMain.handle("console:instance", async (event, action, id, input) => {
    if (!readConnection(event) || isConnecting) return { error: "Connection is unavailable." };
    const source = connectionWindow;
    isConnecting = true;
    try {
      if (action === "inspect") {
        pendingRelay?.close();
        pendingRelay = new ManagedInstance(client, new BridgeProcess(join(helpers, "SloppyElectronBridge")));
        const info = await pendingRelay.prepare(id, store);
        return { info };
      }
      if (!pendingRelay || pendingRelay.id !== id) return { error: "Choose an instance again." };
      if (action === "cancel") {
        pendingRelay.close();
        pendingRelay = null;
        return {};
      }
      if (action === "refresh" || action === "register") return { info: await pendingRelay.refresh(action === "register") };
      if (action !== "connect" || typeof input !== "string" || input.length > 1024) return { error: "Invalid connection." };
      const candidate = pendingRelay;
      await candidate.connect(input);
      if (source.isDestroyed() || pendingRelay !== candidate) return { error: "Connection was closed." };
      pendingRelay = null;
      try { await createDashboardWindow(candidate.key, false, candidate); }
      catch { candidate.close(); return { error: "Could not open this workspace." }; }
      source.close();
      return {};
    } catch (error) {
      return { error: error.message || "Could not connect to this instance." };
    } finally { isConnecting = false; }
  });
  ipcMain.handle("dashboard:stream", async (event, id, action, data) => {
    const frame = event.senderFrame;
    const bound = frame && loadedServers.get(new URL(frame.url).host);
    if (frame?.parent !== null || !bound?.relay || event.sender !== bound.window.webContents ||
        !belongsToSurface(frame.url, dashboardHost(bound.server)) || !["open", "data", "close"].includes(action) ||
        (action !== "close" && typeof data !== "string")) throw new Error("Invalid stream.");
    return bound.relay.stream(id, action, data, (type, text) => {
      if (!event.sender.isDestroyed()) event.sender.send("dashboard:frame", id, type, text);
    });
  });
}

async function restoreServer() {
  try {
    const saved = JSON.parse(await readFile(join(settingsDirectory, "connection.json"), "utf8"));
    return normalizeServer(saved.server);
  } catch (error) {
    if (error.code !== "ENOENT") console.warn("Could not read the saved Sloppy connection.");
    return "";
  }
}

async function saveServer(server) {
  await mkdir(settingsDirectory, { recursive: true });
  const path = join(settingsDirectory, "connection.json");
  const pending = `${path}.tmp`;
  await writeFile(pending, `${JSON.stringify({ server }, null, 2)}\n`, { mode: 0o600 });
  await rename(pending, path);
}

async function openExternal(rawURL) {
  const url = URL.parse(rawURL);
  if (!url || !["http:", "https:"].includes(url.protocol) || url.username || url.password) return;
  if (preferences.openLinks === "sloppy" && dashboardWindow) {
    await browser.openLink(dashboardWindow, url.href);
    return;
  }
  await shell.openExternal(url.href).catch(() => {});
}

function guardWindow(window, host) {
  const contents = window.webContents;
  function guardNavigation(event) {
    if (belongsToSurface(event.url, host)) return;
    event.preventDefault();
    if (host !== connectionHost) void openExternal(event.url);
  }
  contents.on("will-navigate", guardNavigation);
  contents.on("will-redirect", (event) => {
    if (event.isMainFrame) guardNavigation(event);
  });
  contents.setWindowOpenHandler(({ url }) => {
    if (host !== connectionHost) {
      if (belongsToSurface(url, host)) void window.loadURL(url).catch(() => {});
      else void openExternal(url);
    }
    return { action: "deny" };
  });
  contents.on("will-attach-webview", (event) => event.preventDefault());
}

function createConnectionWindow(screen = currentServer ? "setup" : "welcome", instanceId) {
  const url = new URL(connectionURL);
  url.searchParams.set("view", screen);
  if (instanceId) url.searchParams.set("instance", instanceId);
  if (connectionWindow) {
    if (connectionWindow.webContents.getURL() !== url.href) {
      void connectionWindow.loadURL(url.href).catch(() => {});
    }
    connectionWindow.show();
    connectionWindow.focus();
    return;
  }
  const window = new BrowserWindow({
    ...windowChrome,
    title: "Connect to Sloppy",
    width: currentServer ? 590 : 1360,
    height: currentServer ? screen === "console" ? 740 : 540 : 880,
    minWidth: 360,
    minHeight: 435,
    backgroundColor: "#191919",
    icon,
    webPreferences: {
      ...windowPreferences,
      preload: join(connectionRoot, "preload.cjs")
    }
  });
  connectionWindow = window;
  guardWindow(window, connectionHost);
  window.once("closed", () => {
    pendingRelay?.close();
    pendingRelay = null;
    connectionWindow = null;
    dismissUnusedBrowser();
  });
  void window.loadURL(url.href).catch((error) => console.error("Could not open the connection screen.", error.message));
}

async function createDashboardWindow(server, save = false, relay = null) {
  const host = dashboardHost(server);
  const oldWindow = dashboardWindow;
  if (oldWindow && currentServer === server && !relay) {
    oldWindow.show();
    oldWindow.focus();
    return;
  }
  const window = new BrowserWindow({
    ...windowChrome,
    title: "Sloppy",
    width: 1360,
    height: 880,
    minWidth: 730,
    minHeight: 560,
    backgroundColor: "#191919",
    show: false,
    icon,
    webPreferences: { ...windowPreferences, preload: join(connectionRoot, "../dashboard-preload.cjs") }
  });
  const previous = loadedServers.get(host);
  loadedServers.set(host, { server, relay, window });
  window.on("page-title-updated", (event) => event.preventDefault());
  guardWindow(window, host);
  window.once("closed", () => {
    if (loadedServers.get(host)?.window === window) loadedServers.delete(host);
    relay?.close();
    if (dashboardWindow === window) {
      dashboardWindow = null;
      if (currentRelay) { currentServer = ""; currentRelay = null; }
    }
    dismissUnusedBrowser();
  });
  try {
    await window.loadURL(`${clientURL(host)}work`);
    if (save) await saveServer(server);
  } catch (error) {
    if (!window.isDestroyed()) window.destroy();
    if (previous && !previous.window.isDestroyed()) loadedServers.set(host, previous);
    throw error;
  }
  currentServer = server;
  currentRelay = relay;
  devices.clear();
  dashboardWindow = window;
  window.webContents.zoomFactor = preferences.zoom;
  window.show();
  if (oldWindow && !oldWindow.isDestroyed()) oldWindow.close();
}

function installMenu() {
  const isMac = process.platform === "darwin";
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    ...(isMac ? [{ role: "appMenu" }] : []),
    { label: "Connection", submenu: [
      { label: "Change Server…", accelerator: "CmdOrCtrl+Shift+K", click: () => createConnectionWindow("setup") },
      { label: "Sloppy Console…", click: () => createConnectionWindow("console") },
      ...(isMac ? [{ label: "Sloppy Backend…", click: () => createConnectionWindow("backend") }] : []),
      ...(!isMac ? [{ type: "separator" }, { role: "quit" }] : [])
    ] },
    { role: "editMenu" },
    { label: "View", submenu: [
      { label: "Back", accelerator: isMac ? "Cmd+[" : "Alt+Left", click: () => dashboardWindow?.webContents.navigationHistory.goBack() },
      { label: "Forward", accelerator: isMac ? "Cmd+]" : "Alt+Right", click: () => dashboardWindow?.webContents.navigationHistory.goForward() },
      { type: "separator" }, { role: "reload" }, { role: "resetZoom" },
      { role: "zoomIn" }, { role: "zoomOut" }, { role: "togglefullscreen" }
    ] },
    { role: "windowMenu" }
  ]));
}

async function start() {
  await app.whenReady();
  try { preferences = validatePreferences(JSON.parse(await readFile(preferenceFile, "utf8"))); }
  catch { /* Defaults for a new profile or unreadable preferences. */ }
  browser = createBrowserController({
    origin: clientURL("browser"),
    options: { ...windowChrome, width: 1360, height: 880, minWidth: 730, minHeight: 560,
      backgroundColor: "#191919", icon, show: false, webPreferences: windowPreferences },
    canOpen: (event) => readConnection(event) || isDashboard(event),
    searchEngine: () => preferences.engine,
    onDraft: (text) => dashboardWindow?.webContents.send("browser:draft", text),
    connected: () => Boolean(dashboardWindow),
    onWork: () => {
      if (dashboardWindow) { dashboardWindow.show(); dashboardWindow.focus(); }
      else if (connectionWindow) { connectionWindow.show(); connectionWindow.focus(); }
      else createConnectionWindow();
    }
  });
  installWorkspaceBrowser({ canOpen: isDashboard, searchEngine: () => preferences.engine });
  const consoleClient = new ConsoleClient({
    fetch: (url, options) => net.fetch(url, options),
    store: createConsoleStore(settingsDirectory, safeStorage)
  });
  protocol.handle(scheme, (request) => {
    const url = new URL(request.url);
    const managed = loadedServers.get(url.host)?.relay;
    if (managed && (url.pathname === "/health" || url.pathname.startsWith("/v1/"))) {
      return respondViaRelay(managed, request, url);
    }
    if (request.method !== "GET") return new Response(null, { status: 405 });
    if (["browser", connectionHost].includes(url.host) && url.pathname === "/fonts/material-symbols-rounded.woff2") {
      return serveAsset(dashboardRoot, url.pathname);
    }
    if (url.host === "browser") {
      if (url.pathname === "/desktopField.js") return serveAsset(dashboardRoot, url.pathname);
      if (!["/", "/browser.css", "/browser.js", "/organizer.js"].includes(url.pathname)) return new Response(null, { status: 404 });
      return serveAsset(browserRoot, url.pathname, {
        headers: { "content-security-policy": "default-src 'none'; script-src 'self'; style-src 'self'; font-src 'self'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" }
      });
    }
    if (url.host === connectionHost) {
      if (!["/", "/connection.css", "/connection.js", "/console-pane.js", "/backend-pane.js"].includes(url.pathname)) {
        return new Response(null, { status: 404 });
      }
      return serveAsset(connectionRoot, url.pathname, {
        headers: { "content-security-policy": "default-src 'none'; script-src 'self'; style-src 'self'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" }
      });
    }
    const server = loadedServers.get(url.host)?.server;
    if (!server) {
      return new Response(null, { status: 404 });
    }
    if (url.pathname === "/config.json") {
      return Response.json({ ...clientConfig, apiBase: managed ? clientURL(url.host).slice(0, -1) : server,
        desktopInstance: managed?.name, desktopInstanceId: managed?.id,
        desktopRelay: Boolean(managed), desktopConnectionManaged: true, desktopPlatform: process.platform }, {
        headers: { "cache-control": "no-store" }
      });
    }

    const wsURL = new URL(server);
    wsURL.protocol = wsURL.protocol === "https:" ? "wss:" : "ws:";
    return serveAsset(dashboardRoot, url.pathname, {
      allowRoutes: true,
      headers: {
        "content-security-policy": `object-src 'none'; base-uri 'none'; frame-ancestors 'none'; script-src 'self' 'unsafe-inline'; worker-src 'self' blob:; connect-src 'self' ${managed ? "" : server + " " + wsURL.origin}`
      }
    });
  });

  function permitted(permission, origin, isMainFrame, mediaTypes = []) {
    if (!isMainFrame || ![...loadedServers.keys()].some(host => belongsToSurface(origin, host))) return false;
    return [
      "clipboard-sanitized-write", "fullscreen", "local-network", "local-network-access", "loopback-network"
    ].includes(permission) || (permission === "media" && mediaTypes.length > 0 && mediaTypes.every(type => type === "audio"));
  }
  const userSession = session.defaultSession;
  userSession.setPermissionCheckHandler((_contents, permission, origin, details) =>
    permitted(permission, origin, details.isMainFrame, [details.mediaType]));
  userSession.setPermissionRequestHandler((_contents, permission, callback, details) =>
    callback(permitted(permission, details.requestingUrl, details.isMainFrame, details.mediaTypes)));

  ipcMain.handle("connection:get-server", (event) => readConnection(event) ?
    { server: currentRelay ? defaultServer : currentServer || defaultServer, configured: Boolean(currentServer),
      backend: process.platform === "darwin" } : null);
  const backend = createLocalBackend(settingsDirectory, helpers, progress => {
    connectionWindow?.webContents.send("backend:progress", progress);
  });
  ipcMain.handle("dashboard:preferences", async (event, update) => {
    if (!isDashboard(event)) throw new Error("No active workspace.");
    if (update) {
      const next = validatePreferences({ ...preferences, ...update });
      await writeFile(preferenceFile, JSON.stringify(next), { mode: 0o600 });
      preferences = next;
      if (isDashboard(event)) event.sender.zoomFactor = preferences.zoom;
    }
    return { ...preferences, macOS: process.platform === "darwin", backend: await backend.handle("status") };
  });
  ipcMain.handle("dashboard:directory", async (event) => {
    if (!isDashboard(event)) throw new Error("No active workspace.");
    return consoleClient.run(async () => (await consoleClient.loadDirectory()).directory);
  });
  ipcMain.on("dashboard:select-instance", (event, id) => {
    if (isDashboard(event) && typeof id === "string" && id.length > 0 && id.length <= 256 && id !== currentRelay?.id) {
      createConnectionWindow("console", id);
    }
  });
  ipcMain.on("dashboard:manage-devices", (event) => {
    if (isDashboard(event)) void shell.openExternal(consoleOrigin).catch(() => {});
  });
  let versionCheck;
  ipcMain.handle("dashboard:version", async (event, check) => {
    if (!isDashboard(event)) throw new Error("No active workspace.");
    if (!check) return { current: app.getVersion() };
    versionCheck ??= desktopUpdate(app.getVersion(), net.fetch).finally(() => { versionCheck = null; });
    return versionCheck;
  });
  ipcMain.on("dashboard:releases", (event) => {
    if (isDashboard(event)) void shell.openExternal(releasesURL).catch(() => {});
  });
  ipcMain.handle("backend:action", async (event, name) => {
    if (!readConnection(event)) return { available: false };
    try { return await backend.handle(name); }
    catch (error) { return { error: error.message || "The backend is unavailable." }; }
  });
  app.on("before-quit", () => backend.close());
  for (const [channel, screen] of [["dashboard:choose-server", "setup"], ["dashboard:open-console", "console"], ["dashboard:backend", "backend"]]) {
    ipcMain.on(channel, (event) => {
      if (isDashboard(event)) createConnectionWindow(screen);
    });
  }
  installRelayHandlers(consoleClient);
  ipcMain.handle("dashboard:devices", async (event, platform, id) => {
    if (!isDashboard(event)) return { error: "Device preview is unavailable." };
    try {
      if (id === undefined) return { devices: await devices.list(platform) };
      return { preview: await devices.preview(platform, id) };
    } catch (error) {
      return { error: error.code ? "Could not read the device. Check your SDK and device connection." : error.message };
    }
  });
  const consoleActions = {
    refresh: () => consoleClient.loadDirectory(),
    "sign-in": () => consoleClient.startSignIn(),
    poll: () => consoleClient.poll(),
    cancel: () => consoleClient.cancelSignIn(),
    "sign-out": async () => {
      pendingRelay?.close();
      pendingRelay = null;
      if (currentRelay) dashboardWindow?.close();
      return consoleClient.signOut();
    },
    verify: async () => {
      const url = consoleClient.verificationPage();
      if (url) await shell.openExternal(url);
      return consoleClient.state();
    },
    "open-web": async () => {
      await shell.openExternal(consoleOrigin);
      return consoleClient.state();
    }
  };
  for (const [action, work] of Object.entries(consoleActions)) {
    ipcMain.handle(`console:${action}`, async (event) => {
      if (!readConnection(event)) return { ok: false, error: "Console is unavailable." };
      return consoleClient.run(async () => {
        try {
          return { ok: true, state: await work() };
        } catch (error) {
          return { ok: false, state: consoleClient.state(), error: error.message || "Console is unavailable." };
        }
      });
    });
  }
  ipcMain.handle("connection:connect", async (event, address) => {
    if (!readConnection(event) || isConnecting) return { ok: false, error: "Connection is unavailable." };
    isConnecting = true;
    const sourceWindow = connectionWindow;
    try {
      const server = normalizeServer(address);
      await checkServer(server, net.fetch);
      if (sourceWindow.isDestroyed()) return { ok: false, error: "Connection was closed." };
      try {
        await createDashboardWindow(server, true);
      } catch {
        return { ok: false, error: "Could not open the Sloppy workspace. Try again." };
      }
      if (!sourceWindow.isDestroyed()) sourceWindow.close();
      return { ok: true };
    } catch (error) {
      return { ok: false, error: error.message };
    } finally {
      isConnecting = false;
    }
  });

  installMenu();
  app.on("before-quit", () => { pendingRelay?.close(); currentRelay?.close(); });
  currentServer = await restoreServer();
  if (currentServer) {
    try {
      await createDashboardWindow(currentServer);
    } catch {
      createConnectionWindow();
    }
  } else {
    createConnectionWindow();
  }

  app.on("activate", () => {
    if (!dashboardWindow && !connectionWindow) {
      if (currentServer) void createDashboardWindow(currentServer).catch(() => createConnectionWindow());
      else createConnectionWindow();
    }
  });
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on("second-instance", () => {
    const window = browser?.active() || connectionWindow || dashboardWindow;
    if (window?.isMinimized()) window.restore();
    window?.focus();
  });
  app.on("window-all-closed", () => {
    if (preferences.quitOnClose) app.quit();
  });
  start().catch((error) => {
    console.error("Sloppy failed to start.", error.message);
    app.exit(1);
  });
}
