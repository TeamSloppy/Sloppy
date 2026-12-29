const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("sloppyConnection", {
  openBrowser: () => ipcRenderer.send("sloppy:browser"),
  getServer: () => ipcRenderer.invoke("connection:get-server"),
  backend: (action) => ipcRenderer.invoke("backend:action", action),
  onProgress: (callback) => ipcRenderer.on("backend:progress", (_event, data) => callback(data)),
  connect: (address) => ipcRenderer.invoke("connection:connect", address),
  refreshConsole: () => ipcRenderer.invoke("console:refresh"),
  signInToConsole: () => ipcRenderer.invoke("console:sign-in"),
  pollConsoleSignIn: () => ipcRenderer.invoke("console:poll"),
  cancelConsoleSignIn: () => ipcRenderer.invoke("console:cancel"),
  signOutOfConsole: () => ipcRenderer.invoke("console:sign-out"),
  openConsoleVerification: () => ipcRenderer.invoke("console:verify"),
  openConsoleWebsite: () => ipcRenderer.invoke("console:open-web"),
  instance: (action, id, input) => ipcRenderer.invoke("console:instance", action, id, input)
});
