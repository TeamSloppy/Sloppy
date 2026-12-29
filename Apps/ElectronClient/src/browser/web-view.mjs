import { WebContentsView, session } from "electron";
import { website } from "./address.mjs";

export function browserProfile() {
  const profile = session.fromPartition("persist:sloppy-web-profile");
  profile.setPermissionCheckHandler(() => false);
  profile.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
  return profile;
}

export function createWebsiteView(profile, openInTab) {
  const view = new WebContentsView({
    webPreferences: { session: profile, sandbox: true, contextIsolation: true, nodeIntegration: false, webviewTag: false }
  });
  const contents = view.webContents;
  contents.setWindowOpenHandler(({ url }) => {
    const safe = website(url);
    if (safe) openInTab(safe);
    return { action: "deny" };
  });
  for (const event of ["will-navigate", "will-redirect"]) {
    contents.on(event, (event) => {
      if (event.isMainFrame && !website(event.url)) event.preventDefault();
    });
  }
  return view;
}
