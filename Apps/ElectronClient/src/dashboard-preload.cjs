const { contextBridge, ipcRenderer } = require("electron");

const listeners = new Map();
ipcRenderer.on("dashboard:frame", (_event, id, type, data) => listeners.get(id)?.(type, data));

contextBridge.exposeInMainWorld("sloppyDesktop", {
  stream: (id, action, data) => ipcRenderer.invoke("dashboard:stream", id, action, data),
  listen: (id, callback) => {
    listeners.set(id, callback);
    return () => listeners.delete(id);
  },
  openBrowser: () => ipcRenderer.send("sloppy:browser"),
  workspaceBrowserAction: (id, action, value) => ipcRenderer.invoke("workspace-browser:action", id, action, value),
  workspaceBrowserLayout: (id, bounds) => ipcRenderer.send("workspace-browser:layout", id, bounds),
  onWorkspaceBrowserEvent: (callback) => {
    const listener = (_event, data) => callback(data);
    ipcRenderer.on("workspace-browser:event", listener);
    return () => ipcRenderer.off("workspace-browser:event", listener);
  },
  onBrowserDraft: (callback) => {
    const listener = (_event, text) => callback(text);
    ipcRenderer.on("browser:draft", listener);
    return () => ipcRenderer.off("browser:draft", listener);
  },
  openBackend: () => ipcRenderer.send("dashboard:backend"),
  manageDevices: () => ipcRenderer.send("dashboard:manage-devices"),
  version: (check) => ipcRenderer.invoke("dashboard:version", check),
  openReleases: () => ipcRenderer.send("dashboard:releases"),
  preferences: (patch) => ipcRenderer.invoke("dashboard:preferences", patch),
  directory: () => ipcRenderer.invoke("dashboard:directory"),
  selectInstance: (id) => ipcRenderer.send("dashboard:select-instance", id),
  devices: (platform, id) => ipcRenderer.invoke("dashboard:devices", platform, id),
  chooseServer: () => ipcRenderer.send("dashboard:choose-server"),
  openConsole: () => ipcRenderer.send("dashboard:open-console")
});
