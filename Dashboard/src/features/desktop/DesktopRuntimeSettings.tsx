import React, { useEffect, useRef, useState } from "react";
import { normalizeNode } from "../config/configModel";
import { WorkPicker } from "../work/WorkPicker";
import { DesktopFilter } from "./DesktopSection";

type Node = ReturnType<typeof normalizeNode>;
type RuntimeConfig = {
  nodes: Node[];
  acp: { enabled: boolean };
  visor: { scheduler: { enabled: boolean; intervalSeconds: number }; mergeEnabled: boolean;
    tickIntervalSeconds: number; branchTimeoutSeconds: number; idleThresholdSeconds: number };
  proxy: { enabled: boolean; type: string; host: string; port: number; username: string; password: string };
  gitSync: { enabled: boolean; repository: string; branch: string; authToken: string; schedule: { frequency: string; time: string };
    conflictStrategy: string };
};
const runtimeSections = ["nodehost", "visor", "acp", "proxy", "git-sync"] as const;
export function isRuntimeSection(id: string): id is typeof runtimeSections[number] {
  return runtimeSections.some(section => section === id);
}
type Props = {
  section: typeof runtimeSections[number];
  config: RuntimeConfig;
  mutate: (change: (draft: RuntimeConfig) => void) => void;
  children?: React.ReactNode;
};

function Group({ title, children }: { title: string; children: React.ReactNode }) {
  return <section className="desktop-pref-block">
    <h3>{title}</h3>
    {children}
  </section>;
}
function Toggle({ label, value, change }: { label: string; value: boolean; change: (next: boolean) => void }) {
  return <label className="desktop-pref-row">{label}
    <input type="checkbox" checked={value} onChange={event => change(event.target.checked)} />
  </label>;
}
function NumberRow({ label, value, change, min = 1, max = 2147483647 }: {
  label: string; value: number; change: (value: number) => void; min?: number; max?: number;
}) {
  const [text, setText] = useState(String(value));
  useEffect(() => { setText(String(value)); }, [value]);
  const valid = text && Number.isInteger(Number(text)) && Number(text) >= min && Number(text) <= max;
  return <label className="desktop-pref-row">{label}
    <input type="number" step={1} value={text} min={min} max={max} aria-invalid={!valid}
      onBlur={() => { if (!valid) setText(String(value)); }} onChange={event => {
        setText(event.target.value);
        if (event.target.value && event.target.validity.valid) change(Number(event.target.value));
      }} />
  </label>;
}

function NodeIDs({ config, mutate }: Pick<Props, "config" | "mutate">) {
  const nodes = config.nodes || [];
  const original = useRef(nodes);
  const names = nodes.map(node => node.id).join("\n");
  const [lines, setLines] = useState(names);
  const parsed = (value: string) => [...new Set(value.split("\n").map(id => id.trim()).filter(Boolean))];
  useEffect(() => {
    if (parsed(lines).join("\n") !== names) setLines(names);
  }, [names, lines]);
  return <Group title="Nodes">
    <label className="desktop-heartbeat">Node IDs
      <textarea rows={5} value={lines} placeholder="local" onChange={event => {
        const value = event.target.value;
        setLines(value);
        mutate(draft => {
          draft.nodes = parsed(value).map(id => nodes.find(item => item.id === id) ||
            original.current.find(item => item.id === id) || normalizeNode(id));
        });
      }} />
    </label>
    <small>One node per line. The default node is local.</small>
  </Group>;
}

export function DesktopRuntimeSettings({ section, config, mutate, children }: Props) {
  const { visor, proxy, gitSync } = config;
  const [more, setMore] = useState(false);
  return <div className="desktop-runtime-prefs">
    <div className="desktop-preferences">
      {section === "nodehost" && <>
        <p>Remote and local node host configuration.</p>
        <NodeIDs config={config} mutate={mutate} />
      </>}
      {section === "visor" && <>
        <p>Scheduler, runtime maintenance, and merge settings.</p>
        <Group title="Scheduler">
          <Toggle label="Enabled" value={visor.scheduler.enabled} change={value => mutate(draft => { draft.visor.scheduler.enabled = value; })} />
          <NumberRow label="Interval (seconds)" value={visor.scheduler.intervalSeconds}
            change={value => mutate(draft => { draft.visor.scheduler.intervalSeconds = value; })} />
          <small>How often the scheduler runs.</small>
        </Group>
        <Group title="Timeouts">
          <NumberRow label="Tick Interval (s)" value={visor.tickIntervalSeconds}
            change={value => mutate(draft => { draft.visor.tickIntervalSeconds = value; })} />
          <NumberRow label="Branch Timeout (s)" value={visor.branchTimeoutSeconds}
            change={value => mutate(draft => { draft.visor.branchTimeoutSeconds = value; })} />
          <NumberRow label="Idle Threshold (s)" value={visor.idleThresholdSeconds}
            change={value => mutate(draft => { draft.visor.idleThresholdSeconds = value; })} />
        </Group>
        <Group title="Memory Merge">
          <Toggle label="Merge Enabled" value={visor.mergeEnabled} change={value => mutate(draft => { draft.visor.mergeEnabled = value; })} />
        </Group>
      </>}
      {section === "acp" && <>
        <p>ACP targets and agent communication settings.</p>
        <Group title="Agent Communication Protocol">
          <Toggle label="Enabled" value={Boolean(config.acp?.enabled)}
            change={value => mutate(draft => { draft.acp = { ...draft.acp, enabled: value }; })} />
        </Group>
      </>}
      {section === "proxy" && <>
        <p>SOCKS and HTTP proxy credentials and routing.</p>
        <Group title="Proxy Settings">
          <Toggle label="Enabled" value={proxy.enabled} change={value => mutate(draft => { draft.proxy.enabled = value; })} />
          {proxy.enabled && <>
            <WorkPicker label="Proxy type" options={["SOCKS5", "HTTP", "HTTPS"].map(label => ({ id: label.toLowerCase(), label }))}
              value={proxy.type} onChange={type => mutate(draft => { draft.proxy.type = type; })} />
            <label className="desktop-pref-row">Host<input value={proxy.host || ""} placeholder="127.0.0.1"
              onChange={event => mutate(draft => { draft.proxy.host = event.target.value; })} /></label>
            <NumberRow label="Port" value={proxy.port || 1080} max={65535}
              change={value => mutate(draft => { draft.proxy.port = value; })} />
            <label className="desktop-pref-row">Username<input value={proxy.username || ""} autoComplete="off"
              onChange={event => mutate(draft => { draft.proxy.username = event.target.value; })} /></label>
            <label className="desktop-pref-row">Password<input type="password" autoComplete="new-password" value={proxy.password || ""}
              onChange={event => mutate(draft => { draft.proxy.password = event.target.value; })} /></label>
          </>}
        </Group>
      </>}
      {section === "git-sync" && <>
        <p>Repository, schedule, and conflict behavior.</p>
        <Group title="Sync Settings">
          <Toggle label="Enabled" value={gitSync.enabled} change={value => mutate(draft => { draft.gitSync.enabled = value; })} />
          <label className="desktop-pref-row">Repository<input value={gitSync.repository || ""} placeholder="owner/repo"
            onChange={event => mutate(draft => { draft.gitSync.repository = event.target.value; })} /></label>
          <label className="desktop-pref-row">Branch<input value={gitSync.branch || ""} placeholder="main"
            onChange={event => mutate(draft => { draft.gitSync.branch = event.target.value; })} /></label>
          <label className="desktop-pref-row">Auth Token<input value={gitSync.authToken || ""} type="password" autoComplete="new-password"
            onChange={event => mutate(draft => { draft.gitSync.authToken = event.target.value; })} /></label>
          <small>Use a personal access token for private repositories.</small>
        </Group>
        <Group title="Schedule">
          <div className="desktop-pref-row"><span>Frequency</span>
            <DesktopFilter options={["Manual", "Daily", "Weekdays"]} label="Frequency"
              value={["Manual", "Daily", "Weekdays"].find(item => item.toLowerCase() === gitSync.schedule.frequency) || "Daily"}
              onChange={item => mutate(draft => { draft.gitSync.schedule.frequency = item.toLowerCase(); })} />
          </div>
          <label className="desktop-pref-row">Sync Time
            <input type="time" value={gitSync.schedule.time} disabled={gitSync.schedule.frequency === "manual"}
              onChange={event => mutate(draft => { draft.gitSync.schedule.time = event.target.value; })} />
          </label>
        </Group>
        <Group title="Conflict Strategy">
          <WorkPicker label="On conflict" value={gitSync.conflictStrategy} options={[
            { id: "remote_wins", label: "Overwrite local changes" }, { id: "local_wins", label: "Keep local changes" },
            { id: "manual", label: "Stop and resolve manually" }
          ]} onChange={id => mutate(draft => { draft.gitSync.conflictStrategy = id; })} />
        </Group>
      </>}
    </div>
    {section === "acp" ? config.acp?.enabled && children : children &&
      <details className="desktop-provider-sources" onToggle={event => setMore(event.currentTarget.open)}>
        <summary>{section === "git-sync" ? "Sync status and manual sync" : "Advanced settings"}</summary>
        {more && children}
      </details>}
  </div>;
}
