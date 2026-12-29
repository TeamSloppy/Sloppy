const steps = [
  ["resolvingRelease", "Find latest release"],
  ["downloadingChecksum", "Download checksums"],
  ["downloadingArchive", "Download Sloppy backend"],
  ["verifyingArchive", "Verify SHA-256 checksum"],
  ["extractingArchive", "Extract release archive"],
  ["installingFiles", "Install backend and resources"],
  ["creatingCommandLinks", "Create command links"],
  ["verifyingInstallation", "Verify installation"]
];

export function createBackendPane(bridge, onBack) {
  const panel = document.getElementById("backend");
  const title = document.getElementById("backend-title");
  const info = document.getElementById("backend-info");
  const message = document.getElementById("backend-message");
  const progress = document.getElementById("backend-progress");
  const action = document.getElementById("backend-action");
  const upgrade = document.getElementById("backend-update");
  const back = document.getElementById("backend-back");
  let next = "install";
  function display({ progress: update, installed, running, error }) {
    const current = steps.findIndex(([id]) => id === update?.phase);
    progress.hidden = current < 0;
    action.hidden = current >= 0;
    upgrade.hidden = current >= 0 || !installed || Boolean(running) || Boolean(update?.version);
    message.classList.toggle("message-error", Boolean(error || update?.error));
    message.textContent = error || update?.error || update?.detail || "";
    if (current >= 0) {
      title.textContent = "Installing Sloppy Backend";
      info.textContent = steps[current][1];
      progress.querySelector("progress").value = (current + update.fraction) / steps.length;
      progress.querySelector("ol").replaceChildren(...steps.map(([, label], index) => {
        const item = document.createElement("li");
        if (index === current) item.setAttribute("aria-current", "step");
        item.textContent = (index < current ? "✓  " : index === current ? "•  " : "○  ") + label;
        return item;
      }));
      return;
    }
    const ready = Boolean(update?.version || installed);
    title.textContent = ready ? "Sloppy Backend" : update?.error ? "Installation failed" : "Install Sloppy Backend";
    info.textContent = ready ? (running ? "Your local backend is running." : "Your private backend is ready to start.")
      : "Sloppy needs its local backend to run agents and serve your workspace. We’ll download the latest release from GitHub and verify it before installation.";
    if (update?.version) message.textContent = "Installed " + update.version;
    next = ready ? "start" : "install";
    action.textContent = ready ? running ? "Connect" : "Start and connect" : update?.error ? "Retry" : "Install Sloppy";
  }
  bridge.onProgress((progress) => display({ progress }));
  async function perform(name) {
    action.disabled = true;
    upgrade.disabled = true;
    try {
      const result = await bridge.backend(name);
      if (result.server) onBack(result.server);
      else if (result.error) {
        message.textContent = result.error;
        message.classList.add("message-error");
      } else display(result);
    } finally { action.disabled = false; upgrade.disabled = false; }
  }
  action.onclick = () => perform(next);
  upgrade.onclick = () => perform("install");
  back.onclick = () => onBack();
  return { setVisible(value) {
    panel.hidden = !value;
    if (value) void bridge.backend("status").then(display);
  } };
}
