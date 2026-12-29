import { spawn } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { createInterface } from "node:readline";

const guid = value => typeof value === "string" && /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i.test(value);
const same = (left, right) => guid(left) && guid(right) && left.toLowerCase() === right.toLowerCase();
const fingerprint = base64 => createHash("sha256").update(Buffer.from(base64, "base64")).digest("hex");
const normalize = value => typeof value === "string" ? value.trim().toLowerCase().replace(/^sha256:/, "").replaceAll(":", "") : "";
const makeID = () => randomUUID().toUpperCase();

export function confirmHost(input, instance) {
  const url = typeof input === "string" && input.length <= 1024 && URL.parse(input);
  let hash = normalize(input);
  if (url?.protocol === "sloppy:") {
    const query = url.searchParams;
    if (url.host !== "console-connect" || url.username || url.password || url.pathname || url.hash ||
        query.size !== 4 || query.get("v") !== "1" || !same(query.get("instance"), instance.id) ||
        !same(query.get("host"), instance.hostDeviceID)) return false;
    hash = normalize(query.get("fingerprint"));
  }
  return /^[\da-f]{64}$/.test(hash) && hash === instance.hostCertificateFingerprint;
}

export class BridgeProcess {
  #child;
  #pending = new Map();

  constructor(executable) {
    this.#child = spawn(executable, [], { stdio: ["pipe", "pipe", "ignore"], windowsHide: true });
    const output = createInterface({ input: this.#child.stdout });
    output.on("line", (line) => {
      let value;
      try { value = JSON.parse(line); } catch { this.close(); return; }
      if (value.frame) { this.onFrame?.(value.frame); return; }
      if (value.disconnected) { this.#interrupt(); return; }
      const entry = this.#pending.get(value.id);
      if (!entry) return;
      clearTimeout(entry.timeout);
      this.#pending.delete(value.id);
      if (value.error) entry.reject(new Error(value.error));
      else entry.resolve(value);
    });
    this.#child.once("exit", () => this.close());
    this.#child.once("error", () => this.close());
    this.#child.stdin.on("error", () => this.close());
  }

  #interrupt() {
    for (const { timeout, reject } of this.#pending.values()) {
      clearTimeout(timeout);
      reject(new Error("Relay disconnected. Check that the host is online."));
    }
    this.#pending.clear();
    this.onDisconnect?.();
  }

  send(fields) {
    if (!this.#child || this.#pending.size >= 64) return Promise.reject(new Error("Relay is unavailable."));
    const id = fields.request?.requestID || makeID();
    return new Promise((resolve, reject) => {
      const timeout = setTimeout(() => {
        this.#pending.delete(id);
        reject(new Error("This instance did not respond. Check its connection and try again."));
      }, 30000);
      this.#pending.set(id, { timeout, resolve, reject });
      this.#child.stdin.write(JSON.stringify({ id, ...fields }) + "\n");
    });
  }

  close() {
    if (!this.#child) return;
    this.#child.kill();
    this.#child = null;
    this.#interrupt();
  }
}

export function instanceAccess(snapshot, identity) {
  const { instance, host, account, devices, grants } = snapshot;
  if (!guid(account.id) || !guid(instance.id) || !same(host.id, instance.hostDeviceID) ||
      host.status !== "active" || instance.status !== "active" ||
      !host.certificateDER || fingerprint(host.certificateDER) !== instance.hostCertificateFingerprint) {
    throw new Error("The server certificate changed or is unavailable. Check the host in Console.");
  }
  const device = devices.find(item => same(item.id, identity.id));
  if (!device) return { status: "new" };
  if (!same(device.accountID, account.id) || device.signingPublicKey !== identity.signingPublicKey ||
      device.certificateDER !== identity.certificateDER) throw new Error("This device identity does not match Console.");
  if (device.status === "revoked") return { status: "revoked" };
  const grant = grants.find(item => item.status === "active" && same(item.instanceID, instance.id) &&
    same(item.deviceID, device.id) && same(item.accountID, account.id) &&
    item.signingPublicKey === identity.signingPublicKey && item.certificateFingerprint === fingerprint(identity.certificateDER));
  return device.status === "active" && grant ? { status: "ready", grant } : { status: "pending" };
}

// All Console calls go through ConsoleClient.run so refresh-token rotation is serialized.
export class ManagedInstance {
  #bridge;
  #client;
  #snapshot;
  #identity;
  #access;
  #authorization;
  #proof;
  #renewal;
  #streams = new Map();

  constructor(client, bridge) {
    this.#bridge = bridge;
    this.#client = client;
    bridge.onFrame = (frame) => {
      const stream = this.#streams.get(frame.streamID);
      if (!stream) return;
      if (frame.action === "close") this.#streams.delete(frame.streamID);
      stream.deliver(frame.action, frame.data ? Buffer.from(frame.data, "base64").toString("utf8") : "");
    };
    bridge.onDisconnect = () => {
      for (const stream of this.#streams.values()) stream.deliver("close");
      this.#streams.clear();
    };
  }

  get name() { return this.#snapshot?.instance.name || "Sloppy Core"; }
  get id() { return this.#snapshot?.instance.id; }
  get accountID() { return this.#snapshot?.account.id; }
  get key() { return "console:" + this.accountID + ":" + this.id; }

  async prepare(id, deviceStore) {
    const snapshot = await this.#client.run(() => this.#client.inspectInstance(id));
    const store = deviceStore(snapshot.account.id);
    const credential = await store.read();
    const device = await this.#bridge.send({ action: "device", accountID: snapshot.account.id, credential });
    if (device.credential) await store.write(device.credential);
    this.#identity = device.registration;
    return this.#update(snapshot);
  }

  #update(snapshot) {
    if (this.#snapshot && (!same(this.accountID, snapshot.account.id) || !same(this.id, snapshot.instance.id) ||
        !same(this.#snapshot.host.id, snapshot.host.id) ||
        this.#snapshot.host.certificateDER !== snapshot.host.certificateDER)) {
      throw new Error("The selected server changed. Choose it again.");
    }
    this.#snapshot = snapshot;
    this.#access = instanceAccess(snapshot, this.#identity);
    return { status: this.#access.status, name: this.name, host: snapshot.host.name, deviceID: this.#identity.id,
      deviceFingerprint: fingerprint(this.#identity.certificateDER), permissions: this.#access.grant?.permissions ?? [] };
  }

  async refresh(register = false) {
    const snapshot = await this.#client.run(async () => {
      if (register && ["new", "revoked"].includes(this.#access.status)) {
        await this.#client.registerDevice(this.#identity, this.#access.status === "revoked");
      }
      return this.#client.inspectInstance(this.id);
    });
    return this.#update(snapshot);
  }

  async #accessProof() {
    if (!this.#authorization) throw new Error("Confirm the server identity first.");
    if (this.#proof?.proof?.expiresAt > Date.now() + 15000) return this.#proof;
    if (!this.#renewal) {
      this.#renewal = this.#client.run(() => this.#client.proof(this.#authorization))
        .then(value => {
          if (!same(value?.proof?.deviceID, this.#identity.id) || !same(value.proof.instanceID, this.id) ||
              !same(value.proof.accountID, this.accountID) || !(value.proof.expiresAt > Date.now())) {
            throw new Error("Console could not verify access to this instance.");
          }
          this.#proof = value;
          return value;
        }).finally(() => { this.#renewal = null; });
    }
    return this.#renewal;
  }

  async connect(input) {
    if (!confirmHost(input, this.#snapshot.instance)) throw new Error("The fingerprint or connection link does not match this server.");
    await this.refresh();
    if (this.#access.status !== "ready") throw new Error("Approve this device in Console before connecting.");
    const { host, instance } = this.#snapshot;
    this.#authorization = { accountID: this.accountID, deviceID: this.#identity.id, instanceID: instance.id,
      organizationID: this.#access.grant.organizationID };
    await this.#bridge.send({ action: "connect", accountID: this.accountID, hostID: host.id, instanceID: instance.id,
      certificate: host.certificateDER, fingerprint: instance.hostCertificateFingerprint, proof: await this.#accessProof() });
    // Confirm an end-to-end response before replacing the current workspace.
    const response = await this.request("GET", "/v1/auth/me");
    if (response.status !== 200) throw new Error("This device cannot open the selected instance.");
  }

  async request(method, path, body) {
    if (!["GET", "POST", "PUT", "DELETE", "PATCH"].includes(method) ||
        !(path === "/health" || path.startsWith("/v1/"))) throw new Error("Unsupported request.");
    const request = { requestID: makeID(), method, path, body: body ? Buffer.from(body).toString("base64") : undefined };
    const { response } = await this.#bridge.send({ action: "request", request, proof: await this.#accessProof() });
    if (!response || !same(response.requestID, request.requestID)) throw new Error("Invalid Relay response.");
    return response;
  }

  async stream(id, action, payload, deliver) {
    if (!guid(id)) throw new Error("Invalid stream ID.");
    if (action === "open") {
      if (this.#streams.size >= 20 || this.#streams.has(id) || typeof payload !== "string" ||
          !payload.startsWith("/v1/") || !payload.split("?")[0].endsWith("/ws")) throw new Error("Unsupported stream.");
      this.#streams.set(id, { deliver, kind: payload === "/v1/dashboard/terminal/ws" ? "terminal.stream" : "session.stream" });
    }
    const stream = this.#streams.get(id);
    if (!stream) return;
    if (action === "close") this.#streams.delete(id);
    const frame = { streamID: id, action, path: action === "open" ? payload : undefined,
      data: action === "data" ? Buffer.from(payload).toString("base64") : undefined };
    try {
      await this.#bridge.send({ action: "stream", frame, kind: stream.kind, proof: await this.#accessProof() });
    } catch (error) {
      this.#streams.delete(id);
      throw error;
    }
  }

  close() {
    this.#authorization = null;
    this.#proof = null;
    this.#bridge.close();
  }
}
