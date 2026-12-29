import { copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";

const [, , source, reference] = process.argv;
if (!source) throw new Error("Provide a screenshot directory and optionally the ClientNative reference directory.");
const root = resolve(source);
const inventory = readFileSync(new URL("../SCREENS.md", import.meta.url), "utf8");
const gallery = readdirSync(root).filter(file => /^\d{2,3}-[a-z0-9-]+\.png$/.test(file)).sort();

// A comparison is only offered where the earlier Mac storyboard has a relevant view.
const native = {
  1: "migration", 2: "home", 3: "home", 4: "home", 5: "session", 6: "home", 7: "home", 8: "agent",
  9: "session", 10: "search", 13: "welcome", 19: "loading", 20: "backend-install",
  21: "auth-login", 22: "auth-qr", 23: "auth-token", 31: "attention", 32: "sites", 33: "pull-requests",
  35: "today", 36: "scheduled", 37: "workspace", 40: "artifacts", 45: "project", 47: "task",
  49: "project-workflows", 52: "project-canvases", 53: "project-automation", 55: "project-chats",
  83: "browser", 90: "settings-general", 91: "settings-account", 92: "settings-general", 93: "settings-backend",
  94: "settings-usage", 95: "settings-migration", 98: "settings-remote", 99: "settings-mesh",
  100: "settings-providers", 101: "settings-semantic-decisions", 102: "settings-proactivity", 103: "settings-search-tools",
  104: "settings-channels", 105: "settings-agent-plugins", 106: "settings-node-host", 107: "settings-visor",
  108: "settings-acp", 109: "settings-proxy", 110: "settings-git-sync", 111: "settings-worktrees",
  112: "settings-config", 113: "settings-model-routing", 114: "settings-sessions", 115: "settings-approvals",
  116: "settings-mcp", 117: "settings-browser", 118: "settings-voice-mode", 119: "settings-tui",
  121: "settings-compactor", 122: "settings-connect-client", 123: "settings-updates"
};
const order = {
  2: "new-chat", 3: "projects", 8: "agent", 9: "question", 10: "search", 11: "notifications", 12: "chat-actions",
  15: "code", 16: "instances", 17: "device pending approved mismatch personal switch shared", 19: "loading",
  20: "install progress failure ready", 31: "attention", 32: "sites", 33: "pull-requests", 35: "today editor scheduled",
  36: "scheduled detail create", 37: "grid project personal", 40: "library", 42: "projects", 45: "kanban filter moved",
  44: "overview", 47: "task edit comments history", 48: "diff discussion confirm reject", 49: "empty workflows menu",
  52: "canvases", 53: "empty list history", 54: "create trigger edit", 55: "chat", 62: "settings",
  65: "profile", 71: "skills", 72: "tools", 73: "channels",
  75: "config models files channel heartbeat saved", 76: "tools", 80: "terminal", 84: "page split annotate assistant",
  85: "history favorites downloads", 86: "notes", 90: "settings", 94: "usage", 95: "migration", 96: "select destinations preview",
  97: "transfer retry completed", 98: "directory", 99: "mesh connected", 100: "providers add model ollama", 102: "proactivity",
  105: "agent-plugins store registries review installed", 109: "proxy", 111: "worktrees", 113: "model-routing", 114: "sessions",
  115: "approvals", 116: "stdio http mcp", 118: "voice-mode", 122: "qr connect-client", 124: "users admin invite",
  126: "overview active menu", 128: "visor", 130: "memories record filter agent", 134: "plugins health panel",
  135: "logs", 139: "review"
};

// Adjacent list numbers often belong to different flows.
const links = {
  1: [2, 95], 2: [3, 4, 5, 6, 8, 10, 76, 83, 90], 3: [2, 8, 31, 32, 33, 35, 36, 37, 40, 42, 63, 90, 126],
  4: [2, 5, 10, 11, 76], 5: [8, 39, 77], 6: [2, 7, 9], 7: [6, 9], 8: [9, 12, 63], 9: [7, 11, 12, 76],
  10: [8, 42, 2], 11: [8, 9], 12: [3, 8], 13: [14, 83], 14: [13, 15, 16, 18], 15: [14, 16], 16: [17, 18, 14],
  17: [16, 2, 98], 18: [14, 19, 20], 19: [18, 21, 24, 27, 1, 2], 20: [18, 19], 21: [22, 23, 25, 26, 2],
  22: [21, 2, 122], 23: [21, 2], 24: [27, 2], 25: [21, 2], 26: [21, 2], 27: [28], 28: [27, 29], 29: [28, 30], 30: [1, 2],
  31: [8, 66], 32: [6], 33: [34], 34: [33, 9], 35: [36, 47], 36: [35, 74], 37: [38, 39], 38: [37, 39],
  39: [37, 52], 40: [41], 41: [40, 9], 42: [43, 44, 45], 43: [42, 44], 44: [45, 49, 52, 53, 55, 56, 57, 58, 59, 60, 61, 62],
  45: [44, 46, 47], 46: [45, 47], 47: [45, 48, 55], 48: [47, 45], 49: [44, 50, 51], 50: [49, 51], 51: [49, 50],
  52: [38, 39, 44], 53: [54, 51], 54: [49, 53], 55: [44, 8, 9], 56: [44, 77], 57: [44, 47], 58: [44], 59: [44, 68],
  60: [44, 128], 61: [44, 130], 62: [42, 44, 110, 111, 127], 63: [64, 65, 67, 75], 64: [63, 65], 65: [63, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75],
  66: [65, 31], 67: [65, 9], 68: [65], 69: [65, 130], 70: [65, 47], 71: [65, 105], 72: [65, 116],
  73: [65, 104], 74: [65, 36], 75: [65, 100, 102], 76: [2, 77, 78, 79, 80, 81, 82], 77: [76, 56],
  78: [76, 47], 79: [76, 6], 80: [76, 120], 81: [76, 9], 82: [76], 83: [2, 84, 85, 86, 87, 88, 89],
  84: [83, 85, 86, 6], 85: [83, 84], 86: [83, 84], 87: [83, 84], 88: [83], 89: [83, 84],
  90: [91, 92, 93, 94, 95, 98, 99, 100, 113, 123, 2], 91: [90, 16, 124, 21], 92: [90, 18, 83], 93: [90, 20, 123],
  94: [90, 8], 95: [96, 90], 96: [95, 97], 97: [95, 67, 55], 98: [16, 17, 122], 99: [90, 106], 100: [90, 101, 103, 109, 113, 125],
  101: [90, 113], 102: [75, 31], 103: [90, 100], 104: [90, 115], 105: [71, 90], 106: [99, 108, 90],
  107: [90, 128], 108: [90, 106], 109: [90, 100], 110: [90, 62], 111: [62, 90],
  112: [90, 120], 113: [100, 114, 90], 114: [90, 7, 115, 121], 115: [90, 104], 116: [90, 72, 117], 117: [83, 90], 118: [90, 7], 119: [90, 80], 120: [92, 90, 112, 118, 119],
  121: [90, 94], 122: [98, 22], 123: [93, 140, 90], 124: [91, 25, 26], 125: [90, 100],
  126: [3, 127, 128, 129, 133, 134, 135, 136, 137, 138, 139], 127: [126, 62], 128: [126, 107], 129: [130, 131, 132],
  130: [129, 131, 132], 131: [129, 130, 132], 132: [129, 130, 131], 133: [126], 134: [126, 105], 135: [126, 139],
  136: [126, 135], 137: [2], 138: [42, 45, 49, 53, 62, 127], 139: [126, 135], 140: [123]
};

let group;
const groups = [];
const data = inventory.split(/\r?\n/).flatMap(line => {
  if (line.startsWith("## ")) { group = line.slice(3); groups.push(group); }
  const match = line.match(/^- \[(.)\] (\d+)\. (.*)$/);
  if (!match) return [];
  const [, mark, key, caption] = match;
  const [title, ...parts] = caption.split(" · ");
  const id = Number(key);
  if (!links[id]) throw new Error("Missing transitions for screen " + key);
  const preference = (order[id] || "").split(" ");
  function rank(file) {
    const index = preference.indexOf(file.slice(key.length + 1, -4));
    return index >= 0 ? index : 100;
  }
  const pics = gallery.filter(name => name.startsWith(key + "-")).sort((a, b) => rank(a) - rank(b));
  const file = native[id] && "mac-" + native[id] + ".png";
  if (reference && file && existsSync(join(reference, file))) {
    mkdirSync(join(root, "clientnative"), { recursive: true });
    copyFileSync(join(reference, file), join(root, "clientnative", file));
  }
  const ref = file && existsSync(join(root, "clientnative", file)) ? "clientnative/" + file : null;
  return [{ id, key, title: title.replace(/\.$/, ""), subtitle: parts.join(" · "), group,
    done: mark === "x", pics, native: ref, links: links[id] }];
});
const ids = new Set(data.map(row => row.id));
if (!ids.size || ids.size !== data.length || data.some(row => row.links.some(id => !ids.has(id)))) {
  throw new Error("Check screen IDs and transitions in SCREENS.md.");
}
const reachable = new Set([1]);
for (const id of reachable) for (const neighbor of links[id]) reachable.add(neighbor);
if (reachable.size !== data.length) throw new Error("Unreachable screens " +
  data.filter(row => !reachable.has(row.id)).map(row => row.id).join(", "));
const done = data.filter(row => row.done);
const missing = done.filter(row => !row.pics.length);
if (missing.length) console.warn("No screenshot for", missing.map(row => row.key).join(", "));
const stats = { checked: done.length, count: data.length, pictures: data.reduce((n, row) => n + row.pics.length, 0),
  comparisons: data.filter(row => row.native).length, groups };
const template = readFileSync(new URL("./storyboard.html", import.meta.url), "utf8");
writeFileSync(join(root, "index.html"), template.replace("/* INVENTORY */", () =>
  JSON.stringify({ data, stats }).replaceAll("<", "\\u003c")));
console.log(stats.count, "items,", stats.pictures, "screenshots,", stats.comparisons, "comparisons.");
