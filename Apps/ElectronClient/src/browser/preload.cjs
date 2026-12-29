const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("sloppyBrowser", {
  action: (name, value) => ipcRenderer.invoke("browser:action", name, value),
  listen: (callback) => {
    const listener = (_event, state) => callback(state);
    ipcRenderer.on("browser:state", listener);
    return () => ipcRenderer.off("browser:state", listener);
  }
});
