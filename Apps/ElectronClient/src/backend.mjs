import { spawn } from "node:child_process";
import { constants } from "node:fs";
import { access, mkdir, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as delay } from "node:timers/promises";
import { defaultServer } from "./server.mjs";

export function createLocalBackend(directory, helpers, notify) {
  const root = join(directory, "Backend", "current");
  const executable = join(root, "bin", "sloppy");
  let installer;
  let runtime;
  let progress;
  const installed = () => access(executable, constants.X_OK).then(() => true, () => false);
  function update(value) {
    progress = value;
    notify(progress);
  }

  function install() {
    if (installer || runtime) return;
    update({ phase: "resolvingRelease", fraction: 0, detail: "Contacting GitHub Releases" });
    const child = spawn(join(helpers, "SloppyBackendInstaller"), [root], { stdio: ["ignore", "pipe", "ignore"] });
    installer = child;
    createInterface({ input: child.stdout }).on("line", (line) => {
      if (installer !== child) return;
      try { update(JSON.parse(line)); } catch { /* Only structured progress events are presented. */ }
    });
    child.once("error", () => update({ error: "Could not start the installer." }));
    child.once("close", () => {
      if (child !== installer) return;
      installer = null;
      if (!progress?.version && !progress?.error) update({ error: "Installation stopped. Please retry." });
    });
  }

  async function launch() {
    if (installer || !await installed()) throw new Error("Install Sloppy first.");
    if (!runtime) {
      const workspace = join(directory, "Workspace");
      await mkdir(workspace, { recursive: true });
      const config = join(workspace, "sloppy.json");
      await writeFile(config, JSON.stringify({
        listen: { host: "127.0.0.1", port: 25101 },
        workspace: { basePath: workspace, name: "local" }
      }, null, 2), { flag: "wx", mode: 0o600 }).catch(error => { if (error.code !== "EEXIST") throw error; });
      const child = spawn(executable, ["run", "--no-gui", "--config-path", config], { cwd: workspace, stdio: "ignore" });
      runtime = child;
      const clear = () => { if (runtime === child) runtime = null; };
      child.once("error", clear);
      child.once("exit", clear);
    }
    const pid = runtime.pid;
    for (let attempt = 0; attempt < 50 && runtime && pid; attempt++) {
      const response = await fetch(defaultServer + "/health", { redirect: "error", signal: AbortSignal.timeout(600) }).catch(() => null);
      const health = response?.ok ? await response.json().catch(() => null) : null;
      if (health?.pid === pid && health.status === "ok") return { server: defaultServer };
      if (health?.pid && health.pid !== pid) throw new Error("Another Core is already running. Connect to it from Self Hosted.");
      await delay(250);
    }
    throw new Error("Could not start the installed backend. Check that the local port is free.");
  }

  return {
    async handle(action) {
      if (process.platform !== "darwin") return { available: false };
      if (action === "install") install();
      if (action === "start") return launch();
      return { available: true, installed: await installed(), progress, running: Boolean(runtime), location: executable };
    },
    close() { installer?.kill(); runtime?.kill(); }
  };
}
