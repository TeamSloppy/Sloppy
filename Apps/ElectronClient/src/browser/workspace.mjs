import { BrowserWindow, ipcMain } from "electron";
import { destination } from "./address.mjs";
import { browserProfile, createWebsiteView } from "./web-view.mjs";

const validId = (id) => typeof id === "string" && /^[a-z\d-]{1,48}$/i.test(id);

export function installWorkspaceBrowser({ canOpen, searchEngine }) {
  const profile = browserProfile();
  const owners = new WeakMap();

  function close(owner, id) {
    const tab = owner.tabs.get(id);
    if (!tab) return;
    owner.tabs.delete(id);
    if (!owner.window.isDestroyed()) owner.window.contentView.removeChildView(tab.view);
    if (!tab.view.webContents.isDestroyed()) tab.view.webContents.close();
  }

  function ownerFor(sender) {
    if (owners.has(sender)) return owners.get(sender);
    const window = BrowserWindow.fromWebContents(sender);
    if (!window) return null;
    const owner = { window, tabs: new Map(), active: null, bounds: null };
    owners.set(sender, owner);
    window.once("closed", () => { for (const id of owner.tabs.keys()) close(owner, id); });
    sender.on("did-start-navigation", (details) => {
      if (!details.isMainFrame || details.isSameDocument) return;
      for (const id of owner.tabs.keys()) close(owner, id);
      owner.active = null;
      owner.bounds = null;
    });
    return owner;
  }

  function layout(owner) {
    const tab = owner.tabs.get(owner.active);
    for (const next of owner.tabs.values()) next.view.setVisible(next === tab && Boolean(owner.bounds) && !next.error);
    if (tab && owner.bounds) tab.view.setBounds(owner.bounds);
  }

  function add(owner, sender, id) {
    const emit = (event) => { if (!sender.isDestroyed()) sender.send("workspace-browser:event", { id, ...event }); };
    const view = createWebsiteView(profile, (url) => emit({ type: "open", url }));
    const contents = view.webContents;
    view.setVisible(false);
    owner.window.contentView.addChildView(view);
    const tab = { view, error: "" };
    owner.tabs.set(id, tab);
    const publish = () => {
      if (contents.isDestroyed()) return;
      emit({ type: "state", url: contents.getURL(), title: contents.getTitle(), error: tab.error,
        loading: contents.isLoading(), back: contents.navigationHistory.canGoBack(), forward: contents.navigationHistory.canGoForward() });
    };
    for (const event of ["did-navigate", "did-navigate-in-page", "page-title-updated", "did-start-loading", "did-stop-loading"]) {
      contents.on(event, publish);
    }
    contents.on("did-fail-load", (_event, code, _message, _url, isMainFrame) => {
      if (code === -3 || !isMainFrame) return;
      tab.error = "Could not load this page. Check the address and try again.";
      layout(owner);
      publish();
    });
    contents.on("before-input-event", (event, input) => {
      if (input.type === "keyDown" && input.key.toLowerCase() === "w" && (process.platform === "darwin" ? input.meta : input.control)) {
        event.preventDefault();
        emit({ type: "close" });
      }
    });
    contents.once("destroyed", () => close(owner, id));
    return tab;
  }

  ipcMain.on("workspace-browser:layout", (event, id, rect) => {
    if (!canOpen(event)) return;
    const owner = ownerFor(event.sender);
    if (!owner) return;
    owner.active = validId(id) ? id : null;
    const [width, height] = owner.window.getContentSize();
    const zoom = event.sender.zoomFactor;
    if (owner.active && rect && [rect.x, rect.y, rect.width, rect.height].every(Number.isFinite)) {
      const x = Math.max(0, Math.min(width, Math.round(rect.x * zoom)));
      const y = Math.max(0, Math.min(height, Math.round(rect.y * zoom)));
      const w = Math.max(0, Math.min(width - x, Math.round(rect.width * zoom)));
      const h = Math.max(0, Math.min(height - y, Math.round(rect.height * zoom)));
      owner.bounds = w && h ? { x, y, width: w, height: h } : null;
    } else owner.bounds = null;
    layout(owner);
  });

  ipcMain.handle("workspace-browser:action", (event, id, action, input) => {
    if (!canOpen(event) || !validId(id)) return { error: "Browser tab is unavailable." };
    const owner = ownerFor(event.sender);
    if (!owner) return { error: "Browser tab is unavailable." };
    const tab = owner.tabs.get(id);
    switch (action) {
      case "open": {
        const url = destination(input, searchEngine());
        if (!url) return { error: "Enter an address or search term." };
        const next = tab || add(owner, event.sender, id);
        next.error = "";
        void next.view.webContents.loadURL(url).catch(() => {});
        break;
      }
      case "back": tab?.view.webContents.navigationHistory.goBack(); break;
      case "forward": tab?.view.webContents.navigationHistory.goForward(); break;
      case "reload": if (tab) { tab.error = ""; tab.view.webContents.reload(); } break;
      case "close": close(owner, id); break;
      default: return { error: "Unknown browser action." };
    }
    layout(owner);
    return {};
  });
}
