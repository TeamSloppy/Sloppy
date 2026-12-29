export const consoleOrigin = "https://console.sloppy.team";
const identityOrigin = "https://auth.sloppy.team";
const text = (value) => typeof value === "string" ? value : "";

class ConsoleError extends Error {
  constructor(message, status = 0, retryAfter = 0) {
    super(message);
    this.status = status;
    this.retryAfter = retryAfter;
  }
}

function directoryFrom(payload) {
  if (!text(payload?.account?.id) || !Array.isArray(payload.instances)) {
    throw new ConsoleError("Console did not return an instance directory.");
  }
  const organizations = new Map((payload.organizations ?? []).map((item) => [item.id, text(item.name)]));
  const devices = new Map((payload.devices ?? []).map((item) => [item.id, text(item.name)]));
  const online = new Set(payload.onlineDeviceIDs ?? []);
  const status = (item) => ["active", "pending", "revoked"].includes(item.status) ? item.status : "unknown";
  return {
    account: { name: text(payload.account.name), email: text(payload.account.email) },
    devices: (payload.devices ?? []).filter((item) => text(item?.id) && item.accountID === payload.account.id)
      .map((item) => ({ id: item.id, name: text(item.name) || "Unnamed device", status: status(item),
        online: item.status === "active" && online.has(item.id) })),
    instances: payload.instances.filter((item) => text(item?.id)).map((item) => ({
      id: item.id,
      name: text(item.name) || "Unnamed instance",
      status: status(item),
      space: item.spaceID === payload.account.personalSpaceID ? "Personal" : organizations.get(item.spaceID) || "",
      host: devices.get(item.hostDeviceID) || ""
    }))
  };
}

function verificationURL(value) {
  const url = URL.parse(value ?? "");
  if (!url || url.origin !== identityOrigin || url.username || url.password) {
    throw new ConsoleError("Console returned an unexpected sign-in address.");
  }
  return url.href;
}

function credentials(payload, now) {
  if (!text(payload?.accessToken) || !text(payload?.refreshToken)) {
    throw new ConsoleError("Console did not return a session.");
  }
  const seconds = Number.isFinite(payload.expiresIn) && payload.expiresIn > 0 ? payload.expiresIn : 3600;
  return { accessToken: payload.accessToken, refreshToken: payload.refreshToken, expiresAt: now + seconds * 1000 };
}

export class ConsoleClient {
  #fetch;
  #store;
  #now;
  #queue = Promise.resolve();
  #session = null;
  #restored = false;
  #directory = null;
  #snapshot = null;
  #flow = null;
  #notice = "";

  constructor({ fetch, store, now = Date.now }) {
    this.#fetch = fetch;
    this.#store = store;
    this.#now = now;
  }

  run(action) {
    // Console rotates refresh tokens. Serialize loads, refreshes and sign-out.
    const result = this.#queue.then(() => action());
    this.#queue = result.catch(() => {});
    return result;
  }

  state() {
    this.#expire();
    const flow = this.#flow;
    return {
      signedIn: this.#session !== null,
      directory: this.#directory,
      signIn: flow && { userCode: flow.userCode, expiresAt: flow.expiresAt, nextPollAt: flow.nextPollAt },
      notice: this.#notice
    };
  }

  async loadDirectory() {
    if (!this.#restored) {
      this.#session = await this.#store.read().catch(() => null);
      this.#restored = true;
    }
    if (!this.#session) return this.state();
    try {
      if (this.#session.expiresAt <= this.#now() + 30000) await this.#refresh();
      try {
        this.#snapshot = await this.#request("/v1/me", { authenticated: true });
      } catch (error) {
        if (error.status !== 401) throw error;
        await this.#refresh();
        this.#snapshot = await this.#request("/v1/me", { authenticated: true });
      }
      this.#directory = directoryFrom(this.#snapshot);
    } catch (error) {
      if (error.status !== 401) throw error;
      await this.#clearSession();
      this.#notice = "Your Console session expired. Sign in again.";
    }
    return this.state();
  }

  // Main-process only. Never include trust material in state() or the renderer DTOs.
  async inspectInstance(id) {
    await this.loadDirectory();
    const snapshot = this.#snapshot;
    const instance = snapshot?.instances?.find(item => item.id === id && item.status === "active");
    const host = snapshot?.devices?.find(item => item.id === instance?.hostDeviceID && item.status === "active");
    if (!instance || !host?.certificateDER || !instance.hostCertificateFingerprint) {
      throw new ConsoleError("This host has no active connection. Check its status in Console.");
    }
    return { instance, host, account: snapshot.account, devices: snapshot.devices, grants: snapshot.grants ?? [] };
  }

  async registerDevice(device, retry) {
    if (!this.#session || this.#snapshot?.account?.id?.toLowerCase() !== device.accountID?.toLowerCase()) throw new ConsoleError("Sign in again.");
    if (this.#session.expiresAt <= this.#now() + 30000) await this.#refresh();
    if (retry) {
      return this.#request(`/v1/devices/${encodeURIComponent(device.id)}/request-access`, { body: {}, authenticated: true });
    }
    return this.#request("/v1/devices", { body: device, authenticated: true });
  }

  async proof({ accountID, instanceID, deviceID, organizationID }) {
    if (!this.#session || this.#snapshot?.account?.id !== accountID) throw new ConsoleError("Sign in again.");
    if (this.#session.expiresAt <= this.#now() + 30000) await this.#refresh();
    return this.#request(`/v1/instances/${encodeURIComponent(instanceID)}/proof`, {
      body: { deviceID, organizationID: organizationID || undefined }, authenticated: true
    });
  }

  async startSignIn() {
    this.#expire();
    if (this.#session || this.#flow) return this.state();
    const result = await this.#request("/v1/auth/device/start", { body: {} });
    if (!text(result?.flowID) || !text(result?.userCode) || !Number.isFinite(result.expiresIn) || result.expiresIn <= 0) {
      throw new ConsoleError("Console could not start device sign-in.");
    }
    const now = this.#now();
    const interval = Math.max(5, Number(result.interval) || 5) * 1000;
    this.#notice = "";
    this.#flow = {
      id: result.flowID,
      userCode: result.userCode,
      url: verificationURL(result.verificationURL),
      expiresAt: now + Math.min(600, result.expiresIn) * 1000,
      nextPollAt: now + interval,
      interval
    };
    return this.state();
  }

  verificationPage() {
    this.#expire();
    return this.#flow?.url || null;
  }

  cancelSignIn() {
    this.#flow = null;
    this.#notice = "";
    return this.state();
  }

  async poll() {
    this.#expire();
    const flow = this.#flow;
    if (!flow || this.#now() < flow.nextPollAt) return this.state();
    flow.nextPollAt = this.#now() + flow.interval;
    let result;
    try {
      result = await this.#request("/v1/auth/device/poll", { body: { flowID: flow.id } });
    } catch (error) {
      // The broker can increase the provider's polling period.
      if (error.status === 429) {
        flow.interval += 5000;
        flow.nextPollAt = this.#now() + Math.max(flow.interval, error.retryAfter);
        return this.state();
      }
      if ([401, 403, 404, 410].includes(error.status)) {
        this.#flow = null;
        this.#notice = "Console sign-in expired or was declined. Start again.";
        return this.state();
      }
      throw error;
    }
    if (result?.status === "pending") return this.state();
    this.#flow = null;
    await this.#saveSession(credentials(result, this.#now()));
    return this.loadDirectory();
  }

  async signOut() {
    let signOutFailed = false;
    try {
      if (this.#session) {
        if (this.#session.expiresAt <= this.#now()) await this.#refresh();
        await this.#request("/v1/auth/logout", { body: {}, authenticated: true });
      }
    } catch (error) {
      signOutFailed = error.status !== 401;
    }
    this.#flow = null;
    await this.#clearSession();
    this.#notice = signOutFailed ? "Signed out here. Console could not revoke the server session." : "";
    return this.state();
  }

  #expire() {
    if (this.#flow && this.#now() >= this.#flow.expiresAt) {
      this.#flow = null;
      this.#notice = "The sign-in code expired. Start again for a new code.";
    }
  }

  async #refresh() {
    if (!this.#session?.refreshToken) throw new ConsoleError("Your Console session expired.", 401);
    const result = await this.#request("/v1/auth/native/refresh", { body: { refreshToken: this.#session.refreshToken } });
    await this.#saveSession(credentials(result, this.#now()));
  }

  async #saveSession(session) {
    this.#session = session;
    this.#restored = true;
    try {
      await this.#store.write(session);
    } catch {
      this.#notice = "Console sign-in is available for this session. Secure storage is unavailable.";
    }
  }

  async #clearSession() {
    this.#session = null;
    this.#snapshot = null;
    this.#directory = null;
    this.#restored = true;
    await this.#store.clear();
  }

  async #request(path, { body, authenticated = false } = {}) {
    const headers = { accept: "application/json" };
    if (body) headers["content-type"] = "application/json";
    if (authenticated) headers.authorization = `Bearer ${this.#session.accessToken}`;
    let response;
    try {
      response = await this.#fetch(consoleOrigin + path, {
        method: body ? "POST" : "GET",
        body: body && JSON.stringify(body),
        headers,
        credentials: "omit",
        redirect: "error",
        signal: AbortSignal.timeout(15000)
      });
    } catch {
      throw new ConsoleError("Could not reach Sloppy Console. Try again.");
    }
    if (!response.ok) {
      const retryAfter = Number(response.headers.get("retry-after")) || 0;
      const message = response.status === 403 ? "Console denied access to this account." : "Sloppy Console could not complete the request.";
      throw new ConsoleError(message, response.status, retryAfter * 1000);
    }
    if (response.status === 204) return null;
    return response.json().catch(() => { throw new ConsoleError("Console returned an unreadable response."); });
  }
}
