import { createConsolePane } from "./console-pane.js";
import { createBackendPane } from "./backend-pane.js";
import { attachDesktopField } from "/desktopField.js";

const bridge = window.sloppyConnection;
const form = document.querySelector("#setup form");
const address = document.getElementById("server");
const error = document.getElementById("error");
const button = form.querySelector("button");
const welcome = document.getElementById("welcome");
const setup = document.getElementById("setup");
const consoleSection = document.getElementById("console");
const setupButton = document.getElementById("open-setup");
const directButton = document.getElementById("open-server");
let returnToWelcome = false;
attachDesktopField(document.getElementById("welcome-field"), 0, 4200);
const query = new URLSearchParams(location.search);
const consolePane = createConsolePane(bridge, query.get("instance"));
const connection = await bridge.getServer();
address.value = connection?.server || "";
const backend = createBackendPane(bridge, (server) => {
  show("setup");
  if (server) {
    address.value = server;
    form.requestSubmit();
  }
});
document.getElementById("manage-backend").hidden = !connection?.backend;
document.getElementById("manage-backend").onclick = () => show("backend");

function show(stage, focus = true) {
  document.body.dataset.stage = stage;
  welcome.hidden = stage !== "welcome";
  backend.setVisible(stage === "backend");
  setup.hidden = stage !== "setup";
  consoleSection.hidden = stage !== "console";
  if (stage === "console") {
    consolePane.show();
    if (focus) document.getElementById("console-back").focus();
  } else {
    consolePane.hide();
  }
  if (stage === "setup" && focus) {
    address.focus();
    address.select();
  }
  if (stage === "welcome" && focus) setupButton.focus();
}

setupButton.addEventListener("click", () => show("console"));
document.getElementById("open-browser").addEventListener("click", () => bridge.openBrowser());
document.getElementById("console-back").addEventListener("click", () => show("welcome"));
directButton.addEventListener("click", () => {
  returnToWelcome = true;
  show("setup");
});
document.getElementById("console-self-hosted").addEventListener("click", () => {
  returnToWelcome = false;
  show("setup");
});
function leaveSetup() {
  error.textContent = "";
  if (returnToWelcome) {
    show("welcome", false);
    directButton.focus();
  } else {
    show("console");
  }
}
document.getElementById("back").addEventListener("click", leaveSetup);
document.addEventListener("keydown", (event) => {
  if (event.key !== "Escape" || button.disabled || document.querySelector("dialog[open]")) return;
  if (document.body.dataset.stage === "backend") show("setup");
  else if (!setup.hidden) leaveSetup();
  else if (!consoleSection.hidden) {
    if (!document.getElementById("console-device-code").hidden) document.getElementById("console-cancel").click();
    else show("welcome");
  }
});
const requested = query.get("view");
const initial = requested === "backend" && connection?.backend ? "backend"
  : ["setup", "console", "welcome"].includes(requested) ? requested : "welcome";
show(initial, initial !== "welcome");
address.addEventListener("input", () => { error.textContent = ""; });

form.addEventListener("submit", async (event) => {
  event.preventDefault();
  button.disabled = true;
  document.getElementById("back").disabled = true;
  address.readOnly = true;
  button.textContent = "Connecting…";
  error.textContent = "";

  try {
    const result = await bridge.connect(address.value);
    if (!result.ok) error.textContent = result.error;
  } catch {
    error.textContent = "The connection could not be saved. Try again.";
  } finally {
    button.disabled = false;
    document.getElementById("back").disabled = false;
    address.readOnly = false;
    button.textContent = "Connect";
  }
});
