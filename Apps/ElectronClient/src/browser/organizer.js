const get = id => document.getElementById(id);
const read = key => {
  try {
    const data = JSON.parse(localStorage.getItem(key));
    return Array.isArray(data) ? data : [];
  } catch { return []; }
};

const notes = read("notes");
const tasks = read("tasks");
const time = read("time").slice(0, 1000);
let activeSite = "";
let last = performance.now();

function accountTime() {
  const now = performance.now();
  const elapsed = Math.min(now - last, 30000);
  last = now;
  if (!activeSite || elapsed <= 0) return;
  const date = new Date().toLocaleDateString();
  let item = time.find(entry => entry.date === date && entry.site === activeSite);
  if (!item) {
    item = { date, site: activeSite, ms: 0 };
    time.unshift(item);
    time.splice(1000);
  }
  item.ms += elapsed;
  try { localStorage.setItem("time", JSON.stringify(time)); } catch { /* Continue in memory. */ }
}

export function recordTime(tab) {
  accountTime();
  activeSite = !document.hidden && tab?.url && URL.canParse(tab.url) ? new URL(tab.url).hostname : "";
}
window.addEventListener("pagehide", accountTime);
setInterval(accountTime, 15000);

function action(label, click) {
  const button = document.createElement("button");
  button.type = "button";
  button.textContent = label;
  button.onclick = click;
  return button;
}

function row(...children) {
  const div = document.createElement("div");
  div.className = "row";
  div.append(...children);
  return div;
}

function change(key, list, items) {
  try {
    localStorage.setItem(key, JSON.stringify(items));
    list.splice(0, list.length, ...items);
    get("error").textContent = "";
    return true;
  } catch {
    get("error").textContent = "Local storage is full. Remove an item to free space.";
    return false;
  }
}

function showNotes() {
  get("note-list").replaceChildren(...notes.map(item => {
    const node = document.createElement("article");
    const text = document.createElement("p");
    text.textContent = item.text;
    const date = document.createElement("small");
    date.textContent = new Date(item.date).toLocaleString();
    node.append(date, text);
    if (item.image?.startsWith("data:image/")) {
      const image = document.createElement("img");
      image.src = item.image;
      image.alt = "Page annotation";
      node.append(image);
    }
    node.append(row(action("Edit", () => {
      const input = document.createElement("textarea");
      input.value = item.text;
      input.setAttribute("aria-label", "Edit note");
      node.replaceChildren(input, row(action("Cancel", showNotes), action("Save", () => {
        if (input.value.trim() && change("notes", notes, notes.map(entry =>
          entry !== item ? entry : { ...entry, text: input.value.trim() }))) showNotes();
      })));
      input.focus();
    }), action("Remove", () => {
      if (change("notes", notes, notes.filter(entry => item !== entry))) showNotes();
    })));
    return node;
  }));
}

function showTasks() {
  get("tasks-list").replaceChildren(...tasks.map(item => {
    const done = document.createElement("input");
    done.type = "checkbox";
    done.checked = item.done;
    const label = document.createElement("label");
    label.append(done, document.createTextNode(item.title));
    done.onchange = () => {
      change("tasks", tasks, tasks.map(entry => entry !== item ? entry : { ...entry, done: done.checked }));
      showTasks();
    };
    return row(label, action("Remove", () => {
      if (change("tasks", tasks, tasks.filter(entry => item !== entry))) showTasks();
    }));
  }));
}

function showTime() {
  accountTime();
  const date = new Date().toLocaleDateString();
  const today = time.filter(item => item.date === date).sort((a, b) => b.ms - a.ms);
  const total = today.reduce((sum, item) => item.ms + sum, 0);
  const format = ms => Math.floor(ms / 60000) + "m " + Math.floor(ms / 1000 % 60) + "s";
  const heading = document.createElement("h2");
  heading.textContent = "Today · " + format(total);
  get("durations").replaceChildren(heading, ...today.map(item => {
    const bar = document.createElement("progress");
    bar.value = item.ms;
    bar.max = total || 1;
    return row(item.site, bar, format(item.ms));
  }));
}

get("new-note").onsubmit = event => {
  event.preventDefault();
  const input = get("new-note").querySelector("textarea");
  if (input.value.trim() && change("notes", notes, [{ date: Date.now(), text: input.value.trim() }, ...notes])) {
    input.value = "";
    showNotes();
  }
};
get("new-task").onsubmit = event => {
  event.preventDefault();
  const input = get("new-task").querySelector("input");
  if (input.value.trim() && change("tasks", tasks, [{ title: input.value.trim(), done: false }, ...tasks])) {
    input.value = "";
    showTasks();
  }
};

export function openOrganizer(name, current, onSaved) {
  for (const panel of get("organizer").children) {
    if (panel.id.endsWith("-view")) panel.hidden = panel.id !== name + "-view";
  }
  if (name === "notes") showNotes();
  if (name === "tasks") showTasks();
  if (name === "time") showTime();
  if (name === "assistant") {
    get("context").textContent = current?.url ? "Include the page address for " + new URL(current.url).hostname + "." : "Start a new chat.";
    get("question").querySelector("textarea").focus();
  }
  if (name === "site" && current?.url) {
    const url = new URL(current.url);
    get("site-host").textContent = url.host;
    get("site-transport").textContent = url.protocol === "https:" ? "HTTPS" : "HTTP";
    get("zoom-level").value = Math.round(current.zoom * 100);
    get("zoom-percent").textContent = get("zoom-level").value + "%";
  }
  if (name === "annotate") get("save-annotation").onclick = () => {
    const text = current.title || new URL(current.url).hostname;
    const image = get("page-image").toDataURL("image/png");
    if (change("notes", notes, [{ date: Date.now(), text, image }, ...notes])) onSaved();
  };
}

export async function prepareAnnotation(src) {
  const canvas = get("page-image");
  const ctx = canvas.getContext("2d");
  const img = new Image();
  img.src = src;
  await img.decode();
  canvas.width = img.naturalWidth;
  canvas.height = img.naturalHeight;
  const reset = () => ctx.drawImage(img, 0, 0);
  reset();
  get("reset-annotation").onclick = reset;
  function point(event) {
    const rect = canvas.getBoundingClientRect();
    return [(event.clientX - rect.x) * canvas.width / rect.width, (event.clientY - rect.y) * canvas.height / rect.height];
  }
  canvas.onpointerdown = event => {
    canvas.setPointerCapture(event.pointerId);
    ctx.strokeStyle = "#eb584f";
    ctx.lineWidth = Math.max(3, canvas.width / 280);
    ctx.lineCap = "round";
    ctx.beginPath();
    ctx.moveTo(...point(event));
  };
  canvas.onpointermove = event => {
    if (!canvas.hasPointerCapture(event.pointerId)) return;
    ctx.lineTo(...point(event));
    ctx.stroke();
  };
}
