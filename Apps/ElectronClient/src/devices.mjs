import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { access } from "node:fs/promises";
import { join } from "node:path";
import { homedir } from "node:os";

const execute = promisify(execFile);
const validSerial = /^[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,255}$/;
const validSimulator = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;

export function parseAndroid(text) {
  return String(text).split(/\r?\n/).flatMap(line => {
    const [id, state, ...info] = line.trim().split(/\s+/);
    if (!validSerial.test(id) || !["device", "offline", "unauthorized"].includes(state)) return [];
    const model = info.find(part => part.startsWith("model:"))?.slice(6).replace(/_/g, " ");
    return [{ id, platform: "Android", name: model || id, ready: state === "device", state }];
  });
}

export function parseSimulators(text) {
  const { devices } = JSON.parse(text);
  return Object.entries(devices || {}).flatMap(([runtime, list]) => {
    if (!runtime.includes(".iOS-") || !Array.isArray(list)) return [];
    return list.filter(item => item.isAvailable && validSimulator.test(item.udid)).map(item => ({
      id: item.udid, platform: "iOS", name: item.name, state: item.state, ready: item.state === "Booted"
    }));
  });
}

async function androidBridge() {
  const name = process.platform === "win32" ? "adb.exe" : "adb";
  const roots = [process.env.ANDROID_HOME, process.env.ANDROID_SDK_ROOT, join(homedir(), "Library/Android/sdk"),
    join(homedir(), "Android/Sdk"), join(homedir(), "AppData/Local/Android/Sdk")];
  const candidates = roots.filter(Boolean).map(root => join(root, "platform-tools", name));
  if (process.platform !== "win32") candidates.push("/opt/homebrew/bin/adb", "/usr/local/bin/adb", "/usr/bin/adb");
  for (const path of candidates) {
    if (await access(path).then(() => true, () => false)) return path;
  }
  throw new Error("Install Android SDK Platform-Tools or set ANDROID_HOME.");
}

export function deviceInventory() {
  const last = new Map();
  return {
    async list(platform) {
      last.delete(platform);
      if (platform !== "Android" && platform !== "iOS") throw new Error("Select a platform.");
      if (platform === "iOS" && process.platform !== "darwin") throw new Error("iOS simulators require Xcode on a Mac.");
      const android = platform === "Android";
      const executable = android ? await androidBridge() : "/usr/bin/xcrun";
      const args = android ? ["devices", "-l"] : ["simctl", "list", "devices", "available", "-j"];
      const { stdout } = await execute(executable, args, { timeout: 10000, maxBuffer: 2097152, windowsHide: true });
      const devices = android ? parseAndroid(stdout) : parseSimulators(stdout);
      last.set(platform, { devices, executable });
      return devices;
    },

    async preview(platform, id) {
      const inventory = last.get(platform);
      if (!inventory?.devices.some(device => device.ready && device.id === id)) throw new Error("Refresh the device list.");
      const args = platform === "Android"
        ? ["-s", id, "exec-out", "screencap", "-p"]
        : ["simctl", "io", id, "screenshot", "--type=png", "-"];
      const { stdout } = await execute(inventory.executable, args, {
        encoding: "buffer", timeout: 10000, maxBuffer: 20 * 1024 * 1024, windowsHide: true
      });
      if (!stdout.subarray(0, 8).equals(Buffer.from("89504e470d0a1a0a", "hex"))) throw new Error("No preview available.");
      return "data:image/png;base64," + stdout.toString("base64");
    },
    clear() { last.clear(); }
  };
}
