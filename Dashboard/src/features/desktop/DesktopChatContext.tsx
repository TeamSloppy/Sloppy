import React, { useEffect, useRef, useState } from "react";
import { DesktopWorkIcon as Icon } from "../work/DesktopWorkChrome";
import { desktopRequest } from "./desktopData";

export type ContextUsage = { inputTokens: number; inputBudgetTokens: number; compactionThresholdTokens?: number };

function contextReading(usage: ContextUsage | null) {
  if (!usage || !Number.isFinite(usage.inputTokens) || !Number.isFinite(usage.inputBudgetTokens) ||
      usage.inputBudgetTokens <= 0 || usage.inputTokens < 0) return null;
  const occupancy = 100 * usage.inputTokens / usage.inputBudgetTokens;
  return {
    occupancy: Math.min(100, occupancy),
    percent: Math.round(occupancy),
    tone: occupancy >= 90 ? "critical" : occupancy >= 60 ? "warning" : "normal",
    tokens: `${usage.inputTokens.toLocaleString()} of ${usage.inputBudgetTokens.toLocaleString()} tokens`
  };
}

export function DesktopComposerContextUsage({ usage }: { usage: ContextUsage | null }) {
  const reading = contextReading(usage);
  const label = reading ? `Context usage: ${reading.percent}%, ${reading.tokens}` : "Current context unknown";
  const threshold = usage?.compactionThresholdTokens;
  const tone = reading?.tone === "critical" ? "critical" : usage && threshold != null && usage.inputTokens >= threshold ? "warning" : "normal";
  return <span className="desktop-context-ring" role="img" title={label} aria-label={label}
    data-tone={reading ? tone : undefined} style={reading ? { "--context-fill": `${reading.occupancy}%` } as React.CSSProperties : undefined}>
    {!reading && <Icon name="help_outline" />}
  </span>;
}
type Canvas = { id: string; title: string };
export type DesktopContextHost = {
  container: HTMLElement;
  openCanvas: (id: string) => void;
};

export function DesktopChatContext({ usage, projectId, files, canvases, addFiles, attachCanvas, openCanvas, readOnly, workers, todos }: {
  usage: ContextUsage | null;
  projectId: string | null;
  files: File[];
  canvases: string[];
  addFiles: () => void;
  attachCanvas: (id: string) => Promise<void>;
  openCanvas: (id: string) => void;
  readOnly: boolean;
  workers?: React.ReactNode;
  todos?: React.ReactNode;
}) {
  const [choices, setChoices] = useState<Canvas[]>([]);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const [loaded, setLoaded] = useState(false);
  const picker = useRef<HTMLDialogElement>(null);
  const menu = useRef<HTMLDetailsElement>(null);
  const active = useRef(true);
  const reading = contextReading(usage);

  async function loadCanvases() {
    setError("");
    setLoaded(false);
    try {
      const query = new URLSearchParams({ archived: "false" });
      if (projectId) query.set("projectId", projectId);
      const response = await desktopRequest<{ workspaces: Canvas[] }>("/v1/workspaces?" + query);
      if (active.current) setChoices(response.workspaces);
    } catch (reason) {
      if (active.current) setError(reason instanceof Error ? reason.message : "Could not load canvases.");
    } finally { if (active.current) setLoaded(true); }
  }

  useEffect(() => {
    active.current = true;
    if (canvases.length) void loadCanvases();
    return () => { active.current = false; };
  }, [projectId, canvases.length]);

  async function attach(id: string) {
    if (readOnly || saving) return;
    setSaving(true);
    setError("");
    try {
      await attachCanvas(id);
      picker.current?.close();
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : "Could not attach the canvas.");
    } finally { setSaving(false); }
  }

  return <>
    <section className="desktop-inspector-card desktop-inspector-context" data-tone={reading?.tone}>
      <header className="desktop-inspector-card-header"><h2>Context</h2>
        {reading && <span className="desktop-context-percent" aria-hidden="true">{reading.percent}%</span>}
      </header>
      {reading ? <>
        <progress className="desktop-context-progress" value={reading.occupancy} max={100}
          aria-label="Context used" aria-valuetext={`${reading.percent}%, ${reading.tokens}`} />
        <p className="desktop-context-detail">{reading.tokens}</p>
      </> : <p className="desktop-context-detail">Current context unknown</p>}
    </section>
    {workers}
    <section className="desktop-inspector-card desktop-chat-sources">
      <header className="desktop-inspector-card-header">
        <h2>Sources</h2>
        {!readOnly && <details ref={menu} className="desktop-work-tools">
          <summary aria-label="Add source"><Icon name="add" /></summary>
          <div className="desktop-work-tools-menu">
            <button type="button" onClick={() => { menu.current!.open = false; addFiles(); }}>Add files…</button>
            <button type="button" onClick={() => {
              menu.current!.open = false;
              picker.current?.showModal();
              void loadCanvases();
            }}>Attach canvas…</button>
          </div>
        </details>}
      </header>
      {files.map((file, index) => <p key={file.name + index} title={file.name}><Icon name="description" />{file.name}</p>)}
      {canvases.map((id) => <button key={id} type="button" onClick={() => openCanvas(id)}>
        <Icon name="grid_view" />{choices.find((item) => item.id === id)?.title || "Canvas"}
      </button>)}
      <dialog ref={picker} aria-label="Attach canvas" onCancel={(event) => { if (saving) event.preventDefault(); }}>
        <h2>Attach canvas</h2>
        {!loaded && <p role="status">Loading canvases…</p>}
        {error && <p role="alert">{error}</p>}
        {loaded && !choices.length && !error && <p>No canvases available</p>}
        {loaded && choices.map((item) => <button type="button" key={item.id} disabled={saving || canvases.includes(item.id)}
          onClick={() => void attach(item.id)}>{item.title}</button>)}
        <button type="button" disabled={saving} onClick={() => picker.current?.close()}>Cancel</button>
      </dialog>
    </section>
    {todos}
  </>;
}
