import React, { useCallback, useEffect, useState } from "react";
import { fetchAgentConfig, fetchAgents, updateAgentConfig } from "../../api";
import { clearDashboardAuthToken, getDashboardAuthToken } from "../../shared/api/dashboardAuth";
import { resolveApiBase } from "../../shared/api/httpClient";
import { applyDashboardAccent, DASHBOARD_ACCENT_STORAGE_KEY, DESKTOP_ACCENTS, resolveDashboardAccent } from "../../shared/ui/dashboardTheme";
import { defaultProactiveSettings, type HeartbeatSettings } from "../../shared/api/proactivity";
import { ProactivitySettingsFields } from "../agents/components/ProactivitySettingsFields";
import { mergeModelOptions } from "../agents/utils/aggregateProviderModels";
import { WorkPicker } from "../work/WorkPicker";
import { desktopRequest, useDesktopData } from "./desktopData";

export const desktopSections = [
  { id: "account", title: "Account", icon: "person", searchTerms: ["profile", "password", "sign out"] },
  { id: "general", title: "General", icon: "tune", searchTerms: ["server", "search engine", "zoom"] },
  { id: "backend", title: "Sloppy Backend", icon: "package_2", searchTerms: ["install", "local"] },
  { id: "remote", title: "Remote", icon: "devices", searchTerms: ["console", "devices", "relay", "instances"] },
  { id: "proactivity", title: "Proactivity", icon: "notifications", searchTerms: ["agents", "heartbeat", "attention"] }
];
export const desktopTitles: Record<string, string> = { plugins: "Agent Plugins", nodehost: "Node Host" };

type Desktop = NonNullable<Window["sloppyDesktop"]>;
type Preferences = Awaited<ReturnType<Desktop["preferences"]>>;
type Profile = { id: string; name: string; login: string; role: string };
type Token = { id: string; name: string; tokenPrefix?: string };

function Block({ title, children }: { title: string; children: React.ReactNode }) {
  return <section className="desktop-pref-block"><h3>{title}</h3>{children}</section>;
}

function Icon({ name }: { name: string }) {
  return <span aria-hidden="true" className="material-symbols-rounded">{name}</span>;
}

async function accountData() {
  const challenge = await desktopRequest<{ mode: string }>("/v1/auth/challenge");
  if (challenge.mode !== "login_password" && !window.__SLOPPY_CONFIG__?.desktopRelay) return null;
  const profile = await desktopRequest<Profile>("/v1/auth/me");
  const tokens = await desktopRequest<Token[]>("/v1/auth/application-tokens").catch(() => null);
  return { profile, tokens };
}

function Account({ navigate }: { navigate: (id: string) => void }) {
  const { data, busy, error, refresh } = useDesktopData(accountData);
  const [name, setName] = useState("");
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState("");
  useEffect(() => { setName(data?.profile.name || ""); }, [data?.profile.name]);
  async function save() {
    setSaving(true);
    try {
      await desktopRequest("/v1/auth/me", "PATCH", { name: name.trim() });
      await refresh();
      setMessage("Profile saved.");
    } catch { setMessage("Could not save your profile."); }
    finally { setSaving(false); }
  }
  return <>
    <p>Profile, password, recovery codes, application tokens, and sign out.</p>
    {busy && <p role="status">Loading account…</p>}
    <Block title="Profile">
      {!data && !busy && <>
        <p>{error || "Account management requires login/password authentication."}</p>
        <button type="button" onClick={refresh}>Retry</button>
      </>}
      {data && <>
        <div className="desktop-pref-row"><strong>@{data.profile.login}</strong><span>{data.profile.role}</span></div>
        <label className="desktop-pref-row">Display name<input value={name} onChange={event => setName(event.target.value)} /></label>
        <button type="button" disabled={saving || !name.trim() || name.trim() === data.profile.name} onClick={() => void save()}>Save name</button>
        {message && <p role="status">{message}</p>}
      </>}
    </Block>
    {data && <Block title="Application tokens">
      {data.tokens?.map(token => <div key={token.id} className="desktop-pref-row">
        <strong>{token.name}</strong><code>{token.tokenPrefix ? token.tokenPrefix + "…" : ""}</code>
      </div>)}
      {!data.tokens?.length && <p>No application tokens available.</p>}
      <button type="button" onClick={() => navigate("users")}>Users and security</button>
    </Block>}
    <Block title="Sloppy Console">
      <button type="button" onClick={() => window.sloppyDesktop?.openConsole()}>Account and instances</button>
    </Block>
    {Boolean(getDashboardAuthToken()) && !window.__SLOPPY_CONFIG__?.desktopRelay && <button type="button" onClick={() => {
      clearDashboardAuthToken();
      window.location.replace("/work");
    }}>Sign out on this device</button>}
  </>;
}

function General({ backend }: { backend: boolean }) {
  const [prefs, setPrefs] = useState<Preferences | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [accent, setAccent] = useState(() => resolveDashboardAccent("minimal"));
  const update = useCallback(async (next?: Parameters<Desktop["preferences"]>[0]) => {
    setBusy(true);
    setError("");
    try { setPrefs(await window.sloppyDesktop!.preferences(next)); }
    catch { setError("Could not load or save desktop preferences."); }
    finally { setBusy(false); }
  }, []);
  useEffect(() => { void update(); }, [update, backend]);
  useEffect(() => {
    if (!backend) return;
    const refresh = () => { void update(); };
    window.addEventListener("focus", refresh);
    return () => window.removeEventListener("focus", refresh);
  }, [backend, update]);
  if (error) return <p role="alert">{error} <button type="button" onClick={() => void update()}>Retry</button></p>;
  if (!prefs) return <p role="status">Loading preferences…</p>;
  if (backend) return <>
    <p>Install or update the local Sloppy backend from GitHub Releases.</p>
    <Block title="Installation">
      <div className="desktop-pref-inset">
        <div className="desktop-pref-label"><Icon name="package_2" />
          <div><strong>{!prefs.backend.available ? "Local installation is available on macOS." : prefs.backend.running
            ? "Backend running" : prefs.backend.installed ? "Backend installed" : "Backend not installed"}</strong>
            <small>{prefs.backend.running ? "Quit Sloppy before replacing the running backend." :
              prefs.backend.installed ? "Start this backend or install the latest release." : "The local backend runs Sloppy agents."}</small>
          </div>
        </div>
        {prefs.backend.location && <div className="desktop-install-location">
          <small>Installation location</small><code>{prefs.backend.location}</code>
        </div>}
        <div className="desktop-pref-actions">
          <button type="button" onClick={() => void update()} disabled={busy}><Icon name="refresh" /> Refresh</button>
          {prefs.backend.available && <button type="button" className="desktop-prominent" onClick={() => window.sloppyDesktop?.openBackend()}>
            {prefs.backend.installed ? "Manage backend…" : "Install Latest Version…"}
          </button>}
        </div>
      </div>
    </Block>
    <div className="desktop-pref-inset"><div className="desktop-pref-label"><Icon name="verified_user" /><strong>Release verification</strong></div>
      <p>Sloppy verifies the SHA-256 checksum of the downloaded archive before installation.</p>
    </div>
  </>;
  return <>
    <p>Connection, default browser, appearance, accent, and desktop behavior.</p>
    <Block title="Connection">
      <div className="desktop-pref-row desktop-pref-inset">
        <div><small className="desktop-pref-label"><Icon name="dns" /> Server</small>
          <strong>{window.__SLOPPY_CONFIG__?.desktopInstance || new URL(resolveApiBase()).host}</strong>
          <small>Choose another Core server or Sloppy Console instance.</small>
        </div>
        <button type="button" onClick={() => window.sloppyDesktop?.chooseServer()}><Icon name="sync" /> Change Server</button>
      </div>
    </Block>
    <Block title="Default browser">
      <WorkPicker label="Open links in" value={prefs.openLinks} options={[
        { id: "system", label: "System browser" }, { id: "sloppy", label: "Sloppy" }
      ]} onChange={openLinks => { if (!busy) void update({ openLinks }); }} />
      <small>This setting applies to links opened from this client.</small>
    </Block>
    <Block title="Browser search">
      <WorkPicker label="Search engine" value={prefs.engine} options={[
        { id: "google", label: "Google" }, { id: "duckduckgo", label: "DuckDuckGo" }, { id: "bing", label: "Bing" }
      ]} onChange={engine => { if (!busy) void update({ engine }); }} />
    </Block>
    <Block title="Appearance">
      <div className="desktop-accent-options" role="group" aria-label="Accent color">
        <span>Accent color</span>
        {DESKTOP_ACCENTS.map(([label, color]) => <button key={color} type="button" aria-label={label} title={label}
          aria-pressed={color === accent} style={{ "--swatch": color } as React.CSSProperties} onClick={() => {
            try { localStorage.setItem(DASHBOARD_ACCENT_STORAGE_KEY, color); } catch { /* Session only. */ }
            applyDashboardAccent(color);
            setAccent(color);
          }}><Icon name="check" /></button>)}
      </div>
      <WorkPicker label="Interface size" value={String(prefs.zoom)} options={[.85, 1, 1.15, 1.3].map(zoom =>
        ({ id: String(zoom), label: Math.round(zoom * 100) + "%" }))} onChange={zoom => { if (!busy) void update({ zoom: Number(zoom) }); }} />
    </Block>
    {prefs.macOS && <Block title="Desktop behavior">
      <WorkPicker label="When the last window closes" value={prefs.quitOnClose ? "quit" : "keep"} options={[
        { id: "keep", label: "Keep running" }, { id: "quit", label: "Quit Sloppy" }
      ]} onChange={choice => { if (!busy) void update({ quitOnClose: choice === "quit" }); }} />
    </Block>}
  </>;
}

function Remote({ navigate }: { navigate: (id: string) => void }) {
  const load = useCallback(() => window.sloppyDesktop!.directory(), []);
  const { data, busy, error, refresh } = useDesktopData(load);
  useEffect(() => {
    const reload = () => { void refresh(); };
    window.addEventListener("focus", reload);
    return () => window.removeEventListener("focus", reload);
  }, [refresh]);
  return <>
    <p>Connect devices and manage access to your Sloppy instances.</p>
    <Block title="Sloppy Console">
      <div className="desktop-pref-row">
        <span>{busy ? "Loading account…" : data ? data.account.email || data.account.name : "Sign in to see personal and shared instances."}</span>
        <button type="button" disabled={busy} onClick={refresh}><Icon name="refresh" /> Refresh</button>
      </div>
      {error && <p role="alert">Could not load your Console account.</p>}
      {data && data.instances.length === 0 && <p>No instances are linked to this account yet.</p>}
      {data?.instances.map(item => <article key={item.id} className="desktop-pref-row">
        <div><strong>{item.name}</strong><small>{[item.space, item.host].filter(Boolean).join(" · ")}</small></div>
        <span className="desktop-access-status">{item.status}</span>
      </article>)}
      <button type="button" className="desktop-prominent" onClick={() => window.sloppyDesktop?.openConsole()}>
        {data ? "Choose an instance" : "Connect Sloppy Console"}
      </button>
    </Block>
    <Block title="Devices">
      {data?.devices.map(device => <article key={device.id} className="desktop-pref-row">
        <div className="desktop-pref-label"><Icon name="devices" /><strong>{device.name}</strong></div>
        <span className="desktop-access-status">{device.status === "active" ? device.online ? "Online" : "Offline" : device.status}</span>
      </article>)}
      {data && data.devices.length === 0 && <p>No devices registered yet.</p>}
      <p>Review access requests and revoke devices in Sloppy Console under Mesh &amp; devices.</p>
      <button type="button" onClick={() => window.sloppyDesktop?.manageDevices()}>Manage devices in Console <Icon name="open_in_new" /></button>
    </Block>
    <Block title="Pair a device">
      <p>Use a temporary pairing link or a connection QR code.</p>
      <button type="button" onClick={() => navigate("connect-client")}>Connect Client</button>
    </Block>
  </>;
}

function Proactivity() {
  const { data: agents, error, busy } = useDesktopData(fetchAgents);
  const [selected, setSelected] = useState("");
  const [heartbeat, setHeartbeat] = useState<HeartbeatSettings | null>(null);
  const [instructions, setInstructions] = useState("");
  const [models, setModels] = useState<ReturnType<typeof mergeModelOptions>>([]);
  const [message, setMessage] = useState("");
  const [saving, setSaving] = useState(false);
  useEffect(() => {
    if (!selected && agents?.length) setSelected(String(agents[0].id));
  }, [agents, selected]);
  useEffect(() => {
    setMessage("");
    setHeartbeat(null);
    if (!selected) return;
    let cancelled = false;
    void fetchAgentConfig(selected).then(agent => {
      if (cancelled) return;
      if (!agent) { setMessage("Agent configuration unavailable."); return; }
      setHeartbeat({ enabled: false, mode: "checklist", intervalMinutes: 30, proactive: defaultProactiveSettings(),
        ...(agent.heartbeat as Partial<HeartbeatSettings> | undefined) });
      setInstructions(String((agent.documents as { heartbeatMarkdown?: string } | undefined)?.heartbeatMarkdown ?? ""));
      setModels(mergeModelOptions(Array.isArray(agent.availableModels) ? agent.availableModels : []));
    }).catch(() => { if (!cancelled) setMessage("Could not load agent settings."); });
    return () => { cancelled = true; };
  }, [selected]);
  async function save() {
    if (!heartbeat) return;
    setSaving(true);
    const id = selected;
    try {
      const current = await fetchAgentConfig(id);
      if (!current) throw new Error("Agent is unavailable.");
      const { role, selectedModel, plannerModel, documents, channelSessions, runtime, skills, reasoningEffort, automaticModelRouting, autoApproveInput } = current;
      await updateAgentConfig(id, { role, selectedModel, plannerModel,
        documents: { ...(documents as Record<string, unknown>), heartbeatMarkdown: instructions }, channelSessions, runtime, skills,
        reasoningEffort, automaticModelRouting, autoApproveInput, heartbeat });
      setMessage("Settings saved.");
    } catch { setMessage("Could not save agent settings."); }
    finally { setSaving(false); }
  }
  return <>
    <p>Background checks of tasks and pull requests, with attention history.</p>
    {error && <p role="alert">{error}</p>}
    {!busy && !agents?.length ? <p>No agents available.</p> :
      <WorkPicker label="Agent" value={selected} options={(agents || []).map(item =>
        ({ id: String(item.id), label: String(item.displayName || item.id) }))} onChange={id => { if (!saving) setSelected(id); }} />}
    {heartbeat && <>
      <Block title="Schedule">
        <label className="desktop-pref-row">Background checks<input type="checkbox" checked={heartbeat.enabled} disabled={saving}
          onChange={event => setHeartbeat({ ...heartbeat, enabled: event.target.checked })} /></label>
        <label className="desktop-pref-row">Check interval (minutes)
          <input type="number" step={1} min={1} disabled={saving} value={heartbeat.intervalMinutes || ""}
            onChange={event => setHeartbeat({ ...heartbeat, intervalMinutes: Number(event.target.value) })} />
        </label>
        <ProactivitySettingsFields heartbeat={heartbeat}
          onChange={(key, value) => setHeartbeat(current => current && ({ ...current, [key]: value }))} models={models} disabled={saving} />
      </Block>
      <Block title="Instructions">
        <label className="desktop-heartbeat">Tell your agent what deserves attention.
          <textarea rows={5} value={instructions} disabled={saving} onChange={event => setInstructions(event.target.value)} />
        </label>
      </Block>
      <button type="button" className="desktop-prominent desktop-full-width" disabled={saving ||
        !Number.isInteger(heartbeat.intervalMinutes) || heartbeat.intervalMinutes < 1} onClick={() => void save()}>Save changes</button>
    </>}
    {message && <p role="status">{message}</p>}
  </>;
}

export function DesktopPreferences({ id, navigate }: { id: string; navigate: (id: string) => void }) {
  const item = desktopSections.find(entry => entry.id === id);
  return <section className="desktop-preferences">
    <h2>{item?.title}</h2>
    {id === "account" && <Account navigate={navigate} />}
    {(id === "general" || id === "backend") && <General backend={id === "backend"} />}
    {id === "remote" && <Remote navigate={navigate} />}
    {id === "proactivity" && <Proactivity />}
  </section>;
}
