import React, { useEffect, useRef, useState } from "react";
import { formatHttpError, requestJson, resolveApiBase } from "../../shared/api/httpClient";
import { DesktopWorkIcon as Icon } from "./DesktopWorkChrome";
import type { WorkChat } from "./workState";

type Target = {
  id: string;
  hostName: string;
  request: { name: string; target: string; platform: "web" | "macOS" | "iOSSimulator"; simulatorID?: string };
};
type Run = { id: string; configurationID: string; status: string; logs: string; error?: string; previewURL?: string; launchSucceeded?: boolean };
type LaunchState = { configurations: Target[]; runs: Run[]; selectedConfigurationID?: string; recommendedConfigurationID?: string; isArchived?: boolean };
type Simulator = { id: string; name: string; state: string };
const activeStatuses = new Set(["preparing", "building", "launching", "running"]);
const loopback = (hostname: string) => hostname === "localhost" || hostname === "[::1]" || /^127(?:\.\d{1,3}){3}$/.test(hostname);

function isRun(value: unknown): value is Run {
  const run = value as Run | undefined;
  return typeof run?.id === "string" && typeof run.configurationID === "string" &&
    typeof run.status === "string" && typeof run.logs === "string";
}

function readState(value: unknown): LaunchState | null {
  const state = value as LaunchState | undefined;
  if (!Array.isArray(state?.configurations) || !Array.isArray(state.runs) || !state.runs.every(isRun)) return null;
  return state.configurations.every((item) => typeof item?.id === "string" && typeof item.hostName === "string" &&
    typeof item.request?.name === "string" && typeof item.request.target === "string" &&
    ["web", "macOS", "iOSSimulator"].includes(item.request.platform)) ? state : null;
}

export function DesktopLaunchControls({ chat, onPrepare, onPreview }: {
  chat: WorkChat | null;
  onPrepare: () => void;
  onPreview: (url: string) => void;
}) {
  const [state, setState] = useState<LaunchState | null>(null);
  const [error, setError] = useState("");
  const [loadError, setLoadError] = useState("");
  const [busy, setBusy] = useState(false);
  const [options, setOptions] = useState(false);
  const [logs, setLogs] = useState(false);
  const [simulators, setSimulators] = useState<Simulator[] | null>(null);
  const root = useRef<HTMLDivElement>(null);
  const actionInFlight = useRef(false);
  const revision = useRef(0);
  const requestedRun = useRef<string | null>(null);
  const controller = useRef(new AbortController());
  const previewCallback = useRef(onPreview);
  previewCallback.current = onPreview;
  const path = chat ? `/v1/agents/${encodeURIComponent(chat.agentId)}/sessions/${encodeURIComponent(chat.sessionId)}/launch` : "";
  const selected = state?.configurations.find((item) => item.id === (state.selectedConfigurationID || state.recommendedConfigurationID));
  const run = state?.runs.find((item) => item.configurationID === selected?.id);
  const active = Boolean(run && activeStatuses.has(run.status));
  const label = active ? "Stop launch" : "Run";
  const localCore = loopback(new URL(resolveApiBase()).hostname);
  const previewURL = localCore && run?.status === "running" && run.launchSucceeded && selected?.request.platform === "web"
    && run.previewURL?.startsWith("http://127.0.0.1:") ? run.previewURL : undefined;

  useEffect(() => {
    if (!path) return;
    const lifetime = new AbortController();
    controller.current = lifetime;
    let timer: number;
    async function refresh() {
      const current = revision.current;
      if (!actionInFlight.current) {
        const response = await requestJson<LaunchState>({ path, signal: lifetime.signal });
        if (lifetime.signal.aborted) return;
        if (current === revision.current && !actionInFlight.current) {
          const next = response.ok ? readState(response.data) : null;
          if (next) { setState(next); setLoadError(""); }
          else if (response.ok || response.status === 404) { setState(null); setLoadError("Launch is unavailable for this chat."); }
          else setLoadError(formatHttpError(response.status, response.data));
        }
      }
      timer = window.setTimeout(refresh, 2000);
    }
    void refresh();
    return () => { lifetime.abort(); window.clearTimeout(timer); };
  }, [path]);

  useEffect(() => {
    if (!previewURL || !run || requestedRun.current !== run.id) return;
    requestedRun.current = null;
    previewCallback.current(previewURL);
  }, [previewURL, run]);

  useEffect(() => {
    if (!options) return;
    const dismiss = (event: PointerEvent) => { if (!root.current?.contains(event.target as Node)) setOptions(false); };
    document.addEventListener("pointerdown", dismiss);
    return () => document.removeEventListener("pointerdown", dismiss);
  }, [options]);

  async function request<T>(suffix: string, method: "GET" | "POST", body?: unknown) {
    const response = await requestJson<T>({ path: `${path}${suffix}`, method, body, signal: controller.current.signal });
    if (!response.ok || response.data == null) throw new Error(formatHttpError(response.status, response.data));
    return response.data;
  }

  async function updateState(suffix: string, body?: unknown) {
    const next = readState(await request<unknown>(suffix, "POST", body));
    if (!next) throw new Error("Core did not return launch state.");
    setState(next);
  }

  async function operate(action: () => Promise<void>) {
    if (!path || actionInFlight.current) return;
    actionInFlight.current = true;
    revision.current++;
    setBusy(true);
    setError("");
    try { await action(); }
    catch (failure) { if (!controller.current.signal.aborted) { setError(String((failure as Error).message)); setOptions(true); } }
    finally { actionInFlight.current = false; if (!controller.current.signal.aborted) setBusy(false); }
  }

  async function start(target: Target, simulatorID?: string) {
    if (simulatorID) await updateState("/selection", { configurationID: target.id, simulatorID });
    const next = await request<Run>(`/configurations/${encodeURIComponent(target.id)}/start`, "POST");
    if (!isRun(next)) throw new Error("Core did not return the launch attempt.");
    requestedRun.current = next.id;
    setSimulators(null);
    setState((previous) => previous ? { ...previous, runs: [next, ...previous.runs.filter((item) => item.id !== next.id)] } : previous);
  }

  function primary() {
    if (active && run) { void operate(() => updateState(`/runs/${encodeURIComponent(run.id)}/stop`)); return; }
    if (!selected) { onPrepare(); return; }
    if (selected.request.platform === "iOSSimulator" && !selected.request.simulatorID) {
      void operate(async () => {
        const available = await request<Simulator[]>("/simulators", "GET");
        if (!Array.isArray(available)) throw new Error("Core did not return the Simulator list.");
        setSimulators(available);
        setOptions(true);
      });
    } else void operate(() => start(selected));
  }

  return <div ref={root} className="desktop-launch" onKeyDown={(event) => {
    if (event.key === "Escape" && options) { event.stopPropagation(); setOptions(false); }
  }}>
    <button className="desktop-launch-primary" type="button" title={selected?.request.name || "Prepare launch"} aria-label={label}
      disabled={!chat || !state || busy || state.isArchived} onClick={primary} onContextMenu={(event) => { event.preventDefault(); if (chat) setOptions(true); }}>
      <Icon name={active ? "stop" : "play_arrow"} />
    </button>
    {chat && <button className="desktop-launch-options-button" type="button" aria-label="Launch options" aria-expanded={options}
      onClick={() => setOptions(!options)}><Icon name="expand_more" /></button>}
    {options && <section className="desktop-launch-card" aria-label="Launch options">
      <h2>Launch</h2>
      {state?.configurations.map((item) => <button key={item.id} type="button" disabled={busy || state.isArchived}
        aria-pressed={selected?.id === item.id} onClick={() => void operate(async () => {
          await updateState("/selection", { configurationID: item.id }); setSimulators(null);
        })}>
        <Icon name={selected?.id === item.id ? "check" : "terminal"} /><span>{item.request.name}<small>{item.request.platform} · {item.request.target} · {item.hostName}</small></span>
      </button>)}
      {simulators && <section aria-label="Simulators">{simulators.map((item) => <button key={item.id} type="button" disabled={busy}
        onClick={() => { if (selected) void operate(() => start(selected, item.id)); }}>{item.name} · {item.state}</button>)}
        {!simulators.length && <p>No available Simulators on the execution host.</p>}
      </section>}
      {run && <>
        <p role="status">{run.status}</p>
        {previewURL && <button type="button" onClick={() => { onPreview(previewURL); setOptions(false); }}>Open preview</button>}
        <button type="button" aria-expanded={logs} onClick={() => setLogs(!logs)}>Launch logs</button>
        {logs && <pre>{run.logs || "Waiting for output…"}</pre>}
        {run.error && <p role="alert">{run.error}</p>}
      </>}
      {(error || loadError) && <p role="alert">{error || loadError}</p>}
      {state && !state.isArchived && <button type="button" disabled={busy} onClick={() => { setOptions(false); onPrepare(); }}>Prepare launch with agent</button>}
    </section>}
  </div>;
}
