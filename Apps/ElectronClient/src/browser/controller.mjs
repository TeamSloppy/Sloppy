import { BrowserWindow, WebContentsView, dialog, ipcMain, session } from "electron";
import { fileURLToPath } from "node:url";
import { randomUUID } from "node:crypto";
import { destination, website } from "./address.mjs";

// The local toolbar owns the IPC bridge. Websites run in separate sandboxed
// views with no preload, no Sloppy protocol handler and no Core storage.
export function createBrowserController({ origin, options, onWork, onDraft, canOpen, connected, searchEngine }) {
  const profile = session.fromPartition("persist:sloppy-web-profile");
  profile.setPermissionCheckHandler(() => false);
  profile.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
  const tabs = new Map();
  const downloads = [];
  let window;
  let previous;
  let selected = null;
  let secondary = null;
  let overlay = false;
  let collapsed = false;

  function snapshot() {
    return {
      selected, secondary, collapsed, connected: connected(),
      downloads,
      extensions: profile.extensions.getAllExtensions().map(({ id, name, version }) => ({ id, name, version })),
      tabs: [...tabs.values()].map(({ id, view, error }) => {
        const contents = view.webContents;
        return { id, error, title: contents.getTitle(), url: contents.getURL(),
          loading: contents.isLoading(), zoom: contents.zoomFactor, back: contents.navigationHistory.canGoBack(),
          forward: contents.navigationHistory.canGoForward() };
      })
    };
  }

  function publish() {
    if (!window || window.isDestroyed()) return;
    window.webContents.send("browser:state", snapshot());
  }

  function layout() {
    if (!window || window.isDestroyed()) return;
    const [width, height] = window.getContentSize();
    const x = collapsed ? 0 : 216;
    const split = secondary && selected && secondary !== selected && tabs.has(secondary);
    const usable = width - x;
    const first = split ? Math.floor((usable - 4) / 2) : usable;
    for (const [id, tab] of tabs) {
      tab.view.setVisible(!overlay && (id === selected || Boolean(split && id === secondary)) && !tab.error);
      if (id === selected || (split && id === secondary)) {
        tab.view.setBounds({ x: id === selected ? x : x + first + 4, y: 54,
          width: Math.max(1, id === selected ? first : usable - first - 4), height: Math.max(1, height - 54) });
      }
    }
  }

  function closeTab(id) {
    const tab = tabs.get(id);
    if (!tab) return;
    tabs.delete(id);
    if (selected === id) selected = secondary || [...tabs.keys()].at(-1) || null;
    if (secondary === id || secondary === selected) secondary = null;
    window?.contentView.removeChildView(tab.view);
    if (!tab.view.webContents.isDestroyed()) tab.view.webContents.close();
    layout();
    publish();
  }

  function createTab() {
    const view = new WebContentsView({
      webPreferences: { session: profile, sandbox: true, contextIsolation: true, nodeIntegration: false, webviewTag: false }
    });
    const tab = { id: randomUUID(), view, error: "" };
    tabs.set(tab.id, tab);
    window.contentView.addChildView(view);
    const contents = view.webContents;
    contents.setWindowOpenHandler(({ url }) => {
      if (website(url)) navigate(url, true);
      return { action: "deny" };
    });
    for (const event of ["will-navigate", "will-redirect"]) {
      contents.on(event, (event) => {
        if (event.isMainFrame && !website(event.url)) event.preventDefault();
      });
    }
    for (const event of ["did-navigate", "did-navigate-in-page", "page-title-updated", "did-start-loading", "did-stop-loading"]) {
      contents.on(event, publish);
    }
    contents.on("did-fail-load", (_event, code, _detail, _url, isMainFrame) => {
      if (code === -3 || !isMainFrame || !tabs.has(tab.id)) return;
      tab.error = "This page could not be loaded. Check the address and try again.";
      layout();
      publish();
    });
    contents.on("destroyed", () => closeTab(tab.id));
    return tab;
  }

  function navigate(input, fresh = false) {
    const url = destination(input, searchEngine());
    if (!url) return false;
    const tab = (!fresh && tabs.get(selected)) || createTab();
    overlay = false;
    if (fresh) secondary = null;
    selected = tab.id;
    tab.error = "";
    layout();
    void tab.view.webContents.loadURL(url).catch(() => { /* did-fail-load presents the error. */ });
    publish();
    return true;
  }

  function showPrevious() {
    if (previous && !previous.isDestroyed()) previous.show();
  }

  async function open(source) {
    previous = source;
    if (!window) {
      const current = new BrowserWindow({
        ...options,
        title: "Sloppy · Browse",
        webPreferences: { ...options.webPreferences, preload: fileURLToPath(new URL("./preload.cjs", import.meta.url)) }
      });
      window = current;
      current.webContents.setWindowOpenHandler(() => ({ action: "deny" }));
      current.webContents.on("will-navigate", (event) => event.preventDefault());
      current.on("resize", layout);
      current.webContents.on("did-finish-load", () => { overlay = false; layout(); publish(); });
      current.once("closed", () => {
        window = undefined;
        for (const id of tabs.keys()) closeTab(id);
        showPrevious();
      });
      try { await current.loadURL(origin); }
      catch { if (!current.isDestroyed()) current.destroy(); return; }
    }
    window?.show();
    window?.focus();
    if (source && !source.isDestroyed()) source.hide();
    publish();
  }

  ipcMain.on("sloppy:browser", (event) => {
    if (canOpen(event)) void open(BrowserWindow.fromWebContents(event.sender));
  });
  profile.on("will-download", (_event, item) => {
    const entry = { id: randomUUID(), name: item.getFilename(), status: "downloading" };
    downloads.unshift(entry);
    downloads.splice(100);
    publish();
    item.once("done", (_event, state) => { entry.status = state; publish(); });
  });
  ipcMain.handle("browser:action", async (_event, name, value) => {
    if (!window || _event.sender !== window.webContents || _event.senderFrame?.parent !== null ||
        _event.senderFrame.url !== origin) return null;
    const tab = tabs.get(selected);
    const contents = tab?.view.webContents;
    switch (name) {
      case "work":
        window.hide();
        onWork();
        break;
      case "draft":
        if (connected() && typeof value === "string" && value.trim() && value.length < 65536) {
          window.hide();
          onWork();
          onDraft(value);
        }
        break;
      case "sidebar": collapsed = !collapsed; break;
      case "overlay": overlay = value === true; break;
      case "home": selected = null; secondary = null; overlay = false; break;
      case "open": case "new":
        if (!navigate(value, name === "new")) return { ...snapshot(), error: "Enter a web address or a search." };
        break;
      case "select":
        if (tabs.has(value)) {
          if (secondary === value) secondary = selected;
          selected = value;
          overlay = false;
        }
        break;
      case "split":
        if (secondary) secondary = null;
        else if (selected && tabs.size > 1) secondary = [...tabs.keys()].find(id => id !== selected);
        break;
      case "capture":
        if (!contents || !window.isVisible()) return { error: "Open a page first." };
        try {
          const image = await contents.capturePage();
          if (image.isEmpty()) throw new Error();
          return { image: (image.getSize().width > 1280 ? image.resize({ width: 1280 }) : image).toDataURL() };
        } catch { return { error: "Unable to capture this page." }; }
      case "zoom":
        if (contents && Number.isFinite(value)) contents.zoomFactor = Math.min(2, Math.max(.5, value));
        break;
      case "extension-add": {
        const selection = await dialog.showOpenDialog(window, { title: "Choose an unpacked Chromium extension", properties: ["openDirectory"] });
        if (selection.canceled || !selection.filePaths[0]) break;
        const confirmation = await dialog.showMessageBox(window, { type: "warning", buttons: ["Cancel", "Load for this session"],
          defaultId: 0, cancelId: 0, message: "Load this extension in Browse?",
          detail: "Extensions may read and change website data. Only load a folder you trust." });
        if (confirmation.response === 1) {
          try { await profile.extensions.loadExtension(selection.filePaths[0], { allowFileAccess: false }); }
          catch { return { ...snapshot(), error: "Could not load this extension. Check the manifest and permissions." }; }
        }
        break;
      }
      case "extension-remove":
        if (typeof value === "string" && profile.extensions.getAllExtensions().some(item => item.id === value)) profile.extensions.removeExtension(value);
        break;
      case "forget-site": {
        const site = website(contents?.getURL());
        if (!site || !window.isVisible()) break;
        const address = new URL(site).origin;
        const choice = await dialog.showMessageBox(window, { type: "warning", buttons: ["Cancel", "Clear site data"],
          defaultId: 0, cancelId: 0, message: "Clear data for " + address + "?", detail: "You may be signed out on this site." });
        if (choice.response === 1) await profile.clearStorageData({ origin: address });
        break;
      }
      case "close": closeTab(value); break;
      case "back": contents?.navigationHistory.goBack(); break;
      case "forward": contents?.navigationHistory.goForward(); break;
      case "reload":
        if (tab) { tab.error = ""; contents.reload(); }
        break;
    }
    layout();
    return snapshot();
  });
  return {
    active: () => window?.isVisible() ? window : null,
    openLink: async (source, url) => {
      if (!website(url)) return;
      await open(source);
      if (window && !window.isDestroyed()) navigate(url, true);
    },
    dismissHidden: () => {
      if (window && !window.isVisible()) {
        previous = null;
        window.close();
      }
    }
  };
}
