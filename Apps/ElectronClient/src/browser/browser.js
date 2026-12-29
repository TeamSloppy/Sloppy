import { openOrganizer, prepareAnnotation, recordTime } from "./organizer.js";
import { attachDesktopField } from "./desktopField.js";
const host = window.sloppyBrowser;
const get = (id) => document.getElementById(id);
const stopField = attachDesktopField(get("background"), 600);
window.addEventListener("pagehide", () => stopField?.(), { once: true });
const read = (key) => {
  try {
    const data = JSON.parse(localStorage.getItem(key));
    if (Array.isArray(data)) return data.filter(item => typeof item?.url === "string" && URL.canParse(item.url));
  } catch { /* Corrupt browser state should not block navigation. */ }
  return [];
};
const pins = read("favorites");
const visits = read("visits");
let current;
let library = false;
let category = "visits";
let panel = "";
let state;
let lastURL = "";

function saveList(key, data) {
  try { localStorage.setItem(key, JSON.stringify(data)); } catch { get("error").textContent = "Could not save your changes."; }
}

function button(label, title, action, icon) {
  const item = document.createElement("button");
  item.textContent = label;
  item.title = title;
  item.onclick = action;
  if (icon) { item.className = "icon"; item.setAttribute("aria-label", title); }
  return item;
}

function list(container, items, open, remove, empty) {
  const nodes = items.map((item) => {
    const row = document.createElement("div");
    row.className = item === current ? "row active" : "row";
    const title = item.title || item.url || "New tab";
    row.append(button(title, item.url, () => open(item)));
    if (remove) row.append(button("close", "Remove " + title, () => remove(item), true));
    return row;
  });
  if (!items.length && empty) {
    const note = document.createElement("p");
    note.textContent = empty;
    nodes.push(note);
  }
  get(container).replaceChildren(...nodes);
}

function showCollections() {
  const open = item => go("new", item.url);
  const query = get("filter").value.trim().toLowerCase();
  const match = item => [item.title, item.url, item.name].join(" ").toLowerCase().includes(query);
  list("pins", pins, open, (item) => {
    pins.splice(pins.indexOf(item), 1);
    saveList("favorites", pins);
    showCollections();
  }, "Pin pages to keep them here.");
  list("bookmarks", pins.filter(match), open, (item) => {
    pins.splice(pins.indexOf(item), 1);
    saveList("favorites", pins);
    showCollections();
  }, "No matching favorites.");
  list("visits", visits.filter(match), open, (item) => {
    visits.splice(visits.indexOf(item), 1);
    saveList("visits", visits);
    showCollections();
  }, "Your browsing history will appear here.");
  const downloads = state.downloads.filter(match).map(item => {
    const row = document.createElement("p");
    row.textContent = item.name + " · " + item.status;
    return row;
  });
  get("downloads").replaceChildren(...(downloads.length ? downloads : ["No downloads in this session."]));
  const extensions = state.extensions.map(item => {
    const row = document.createElement("div");
    row.className = "row";
    row.append(item.name + " · " + item.version, button("Remove", "Remove " + item.name, () => go("extension-remove", item.id)));
    return row;
  });
  get("extension-list").replaceChildren(...(extensions.length ? extensions : ["No extensions loaded."]));
  const byHost = new Map();
  for (const visit of visits) {
    const key = new URL(visit.url).host;
    const site = byHost.get(key) || { url: visit.url, title: key, count: 0 };
    site.count++;
    byHost.set(key, site);
  }
  list("frequent", [...byHost.values()].sort((a, b) => b.count - a.count).slice(0, 5), open, null,
    "Your frequently visited sites will appear here.");
  get("favorite").disabled = !current?.url || pins.some(item => item.url === current.url);
}

function render(next) {
  if (!next) return;
  state = next;
  current = state.tabs.find(tab => tab.id === state.selected);
  get("error").textContent = state.error || current?.error || "";
  document.body.classList.toggle("compact", state.collapsed);
  document.querySelector("aside").hidden = state.collapsed;
  get("home").setAttribute("aria-current", !current && !library && !panel);
  for (const id of ["time", "notes", "tasks", "browse"]) get(id).setAttribute("aria-current", panel === id || (id === "browse" && !panel && !library));
  get("history").setAttribute("aria-current", library);
  get("assistant").title = state.connected ? "Return to Work" : "Connect an instance to use an agent";
  get("start").hidden = Boolean(current || library || panel);
  get("organizer").hidden = !panel;
  get("library").hidden = !library;
  get("split").hidden = !current || state.tabs.length < 2;
  get("split").setAttribute("aria-pressed", Boolean(state.secondary));
  get("annotate").hidden = get("settings").hidden = !current?.url;
  get("annotate").disabled = Boolean(current?.error || panel || library);
  get("address").hidden = !current;
  get("heading").hidden = Boolean(current);
  get("back").disabled = !current?.back;
  get("forward").disabled = !current?.forward;
  const field = get("address").querySelector("input");
  if (document.activeElement !== field) field.value = current?.url || "";
  get("security").textContent = current?.url.startsWith("https:") ? "lock" : "public";
  list("tabs", state.tabs, item => go("select", item.id), item => go("close", item.id));
  if (current?.url && !current.loading && !current.error && lastURL !== current.url && URL.canParse(current.url)) {
    lastURL = current.url;
    visits.unshift({ url: current.url, title: current.title, time: Date.now() });
    visits.splice(500);
    saveList("visits", visits);
  }
  recordTime(!current?.error && !library && !panel ? current : null);
  showCollections();
}

async function go(name, value) {
  if (["new", "open", "select", "home"].includes(name)) { library = false; panel = ""; }
  render(await host.action(name, value));
}

for (const name of ["sidebar", "work", "back", "forward", "home"]) get(name).onclick = () => go(name);
get("history").onclick = async () => {
  panel = "";
  library = true;
  selectCategory("visits");
  await go("overlay", true);
};
function selectCategory(id) {
  category = id;
  for (const type of ["visits", "favorites", "downloads", "extensions"]) {
    get(type + "-tab").setAttribute("aria-current", type === category);
    get(type === "favorites" ? "bookmarks" : type).hidden = type !== category;
  }
  get("filter").hidden = category === "extensions";
}
for (const name of ["visits", "favorites", "downloads", "extensions"]) get(name + "-tab").onclick = () => selectCategory(name);
get("filter").oninput = showCollections;
get("add-extension").onclick = () => go("extension-add");
get("forget-site").onclick = () => go("forget-site");
get("zoom-level").oninput = event => {
  get("zoom-percent").textContent = event.currentTarget.value + "%";
  void go("zoom", Number(event.currentTarget.value) / 100);
};
get("split").onclick = () => go("split");
async function showPanel(name) {
  panel = name;
  library = false;
  await go("overlay", true);
  openOrganizer(name, current, () => showPanel("notes"));
}
for (const name of ["notes", "tasks", "time"]) get(name).onclick = () => showPanel(name);
get("settings").onclick = () => showPanel("site");
get("annotate").onclick = async () => {
  const capture = await host.action("capture");
  if (!capture?.image) { get("error").textContent = capture?.error || "No image available."; return; }
  await prepareAnnotation(capture.image);
  await showPanel("annotate");
};
get("return").onclick = () => {
  panel = "";
  library = false;
  return go("overlay", false);
};
get("new").onclick = async () => {
  await go("home");
  get("search").querySelector("input").focus();
};
get("assistant").onclick = () => state.connected ? showPanel("assistant") : go("work");
get("question").onsubmit = async event => {
  event.preventDefault();
  const input = get("question").querySelector("textarea");
  const question = input.value.trim();
  if (!question) return;
  const url = current?.url && URL.parse(current.url);
  const draft = url ? question + "\n\n" + url.origin + url.pathname : question;
  await go("draft", draft);
  input.value = "";
  get("return").click();
};
get("refresh").onclick = () => go("reload");
get("globe").onclick = get("browse").onclick = () => go("home");
get("favorite").onclick = () => {
  if (!current?.url) return;
  pins.push({ url: current.url, title: current.title });
  saveList("favorites", pins);
  showCollections();
};
for (const name of ["quick", "search", "address"]) {
  const form = get(name);
  const input = form.querySelector("input");
  input.onfocus = () => input.select();
  form.onsubmit = (event) => {
    event.preventDefault();
    const text = input.value.trim();
    if (!text) return;
    if (name !== "address") input.value = "";
    input.blur();
    void go(name === "address" ? "open" : "new", text);
  };
}
host.listen(render);
document.addEventListener("visibilitychange", () => recordTime(!panel && !library ? current : null));
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && (panel || library)) get("return").click();
  if (!event.metaKey && !event.ctrlKey) return;
  if (event.key.toLowerCase() === "l") {
    event.preventDefault();
    get(current ? "address" : "search").querySelector("input").focus();
  }
  if (event.key.toLowerCase() === "t") { event.preventDefault(); get("new").click(); }
});
void go("state");
