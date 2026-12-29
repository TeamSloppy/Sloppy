export function createConsolePane(connection, requestedInstanceId) {
  const elements = Object.fromEntries([...document.querySelectorAll("[id^='console-']")]
    .map((element) => [element.id.slice("console-".length), element]));
  const controls = {
    signIn: elements["sign-in"],
    verify: elements.verify,
    cancel: elements.cancel,
    refresh: elements.refresh,
    website: elements.website,
    signOut: elements["sign-out"]
  };
  let active = false;
  let busy = false;
  let timer;
  let state = null;
  let selectedID;
  let action;
  let connecting = false;

  function render() {
    const signIn = state?.signIn;
    const directory = state?.directory;
    elements.intro.hidden = Boolean(state?.signedIn || signIn);
    elements["signed-out"].hidden = Boolean(state?.signedIn || signIn);
    elements["device-code"].hidden = !signIn;
    elements["signed-in"].hidden = !state?.signedIn;
    elements.code.textContent = signIn?.userCode || "";
    elements.account.textContent = directory ? (directory.account.email || directory.account.name) : "";
    elements.empty.hidden = !directory || directory.instances.length !== 0;
    elements.instances.replaceChildren(...(directory?.instances ?? []).map(renderInstance));
    for (const control of Object.values(controls)) control.disabled = busy;
    elements.status.textContent = state?.notice || (signIn ? "Waiting for approval…" : "");
    if (active && !busy && requestedInstanceId && directory && !elements.detail.open) {
      const instance = directory.instances.find((item) => item.id === requestedInstanceId && item.status === "active");
      requestedInstanceId = null;
      if (instance) chooseInstance(instance);
    }
  }

  function chooseInstance(instance) {
    selectedID = instance.id;
    elements.name.textContent = instance.name;
    elements.host.textContent = instance.host;
    elements.pin.value = "";
    elements["device-status"].textContent = "Checking access…";
    elements.identity.hidden = true;
    elements["verify-form"].hidden = true;
    elements.detail.showModal();
    void instanceAction("inspect");
  }

  function renderInstance(instance) {
    const row = document.createElement("li");
    const text = document.createElement("div");
    const title = document.createElement("strong");
    title.textContent = instance.name;
    text.append(title);
    if (instance.space || instance.host) {
      const details = document.createElement("small");
      details.textContent = [instance.space, instance.host].filter(Boolean).join(" · ");
      text.append(details);
    }
    const status = document.createElement("span");
    status.className = "instance-status";
    status.textContent = { active: "Active", pending: "Pending", revoked: "Revoked", unknown: "Unknown" }[instance.status];
    row.append(text, status);
    if (instance.status === "active") {
      const choose = document.createElement("button");
      choose.className = "secondary choose-instance";
      choose.type = "button";
      choose.textContent = "Connect";
      choose.disabled = busy;
      choose.setAttribute("aria-label", "Connect to " + instance.name);
      choose.onclick = () => chooseInstance(instance);
      row.append(choose);
    }
    return row;
  }

  function showAccess(info) {
    elements.host.textContent = info.host;
    elements.identity.hidden = false;
    elements.device.textContent = info.deviceID;
    elements["device-fingerprint"].textContent = info.deviceFingerprint;
    elements["verify-form"].hidden = info.status !== "ready";
    const permissions = info.permissions.map(value => value.replaceAll("_", " ")).join(", ");
    const [message, label, next] = {
      new: ["Register this device with your account, then approve its access on the server.", "Request access", "register"],
      revoked: ["This device’s access was revoked. Ask the owner for access again.", "Request access again", "register"],
      pending: ["Waiting for device approval. Approve access on the server, then refresh.", "Refresh", "refresh"],
      ready: [permissions ? "Access granted · " + permissions : "Device approved", "Connect", "connect"]
    }[info.status];
    elements["device-status"].textContent = message;
    elements.action.textContent = label;
    action = next;
  }

  async function instanceAction(next) {
    if (connecting) return;
    if (next === "connect" && !elements.pin.reportValidity()) return;
    connecting = true;
    action = next;
    elements["connect-error"].textContent = "";
    elements.action.textContent = next === "connect" ? "Connecting…" : "Checking…";
    elements.action.disabled = elements.dismiss.disabled = true;
    try {
      const { info, error } = await connection.instance(next, selectedID, elements.pin.value);
      if (error) throw new Error(error);
      if (info) showAccess(info);
    } catch (error) {
      if (next === "inspect") elements["device-status"].textContent = "Could not check access.";
      elements["connect-error"].textContent = error.message || "Connection failed.";
      elements.action.textContent = next === "connect" ? "Connect" : "Retry";
    } finally {
      connecting = false;
      elements.action.disabled = elements.dismiss.disabled = false;
    }
  }

  elements.action.onclick = () => void instanceAction(action);
  elements.dismiss.onclick = () => elements.detail.close();
  elements.manage.onclick = () => void run(connection.openConsoleWebsite);
  elements["verify-form"].onsubmit = (event) => { event.preventDefault(); void instanceAction("connect"); };
  elements.detail.oncancel = (event) => { if (connecting) event.preventDefault(); };
  elements.detail.onclose = () => {
    elements.pin.value = "";
    elements.identity.open = false;
    void connection.instance("cancel", selectedID);
  };

  function schedulePoll(minimum = 0) {
    clearTimeout(timer);
    if (!active || !state?.signIn) return;
    const next = Math.min(state.signIn.nextPollAt, state.signIn.expiresAt);
    timer = setTimeout(() => { void run(connection.pollConsoleSignIn, true); }, Math.max(minimum, next - Date.now(), 50));
  }

  async function run(action, polling = false) {
    if (busy) {
      if (polling) schedulePoll(500);
      return;
    }
    busy = true;
    clearTimeout(timer);
    if (!polling) elements.error.textContent = "";
    render();
    let failed = false;
    try {
      const result = await action();
      if (result.state) state = result.state;
      failed = !result.ok;
      elements.error.textContent = result.ok ? "" : result.error;
    } catch {
      failed = true;
      elements.error.textContent = "Could not reach Sloppy Console. Try again.";
    } finally {
      busy = false;
      render();
      schedulePoll(failed ? 5000 : 0);
    }
  }

  controls.signIn.onclick = () => { void run(connection.signInToConsole); };
  controls.verify.onclick = () => { void run(connection.openConsoleVerification); };
  controls.cancel.onclick = () => { void run(connection.cancelConsoleSignIn); };
  controls.refresh.onclick = () => { void run(connection.refreshConsole); };
  controls.website.onclick = () => { void run(connection.openConsoleWebsite); };
  controls.signOut.onclick = () => { void run(connection.signOutOfConsole); };
  window.addEventListener("focus", () => {
    if (active && state?.signedIn) void run(connection.refreshConsole);
  });
  return {
    show() {
      active = true;
      void run(connection.refreshConsole);
      schedulePoll();
    },
    hide() {
      active = false;
      clearTimeout(timer);
    }
  };
}
