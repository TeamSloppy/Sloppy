import React, { useEffect, useRef, useState } from "react";
import { DesktopWorkIcon as Icon } from "../work/DesktopWorkChrome";
import { desktopRequest } from "./desktopData";

type Usage = { inputTokens: number; inputBudgetTokens: number };
type Canvas = { id: string; title: string };
export type DesktopContextHost = {
  container: HTMLElement;
  openCanvas: (id: string) => void;
};

export function DesktopChatContext({ usage, projectId, files, canvases, addFiles, attachCanvas, openCanvas, readOnly }: {
  usage: Usage | null;
  projectId: string | null;
  files: File[];
  canvases: string[];
  addFiles: () => void;
  attachCanvas: (id: string) => Promise<void>;
  openCanvas: (id: string) => void;
  readOnly: boolean;
}) {
  const [choices, setChoices] = useState<Canvas[]>([]);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const [loaded, setLoaded] = useState(false);
  const picker = useRef<HTMLDialogElement>(null);
  const menu = useRef<HTMLDetailsElement>(null);
  const active = useRef(true);
  const usageKnown = usage != null && usage.inputBudgetTokens > 0 && usage.inputTokens >= 0;
  const percent = usageKnown ? Math.round(100 * usage.inputTokens / usage.inputBudgetTokens) : 0;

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
    <section>
      <h2>Context</h2>
      {usageKnown ? <>
        <progress value={Math.min(100, percent)} max={100} aria-label="Context used" />
        <p>{usage.inputTokens.toLocaleString()} of {usage.inputBudgetTokens.toLocaleString()} tokens · {percent}%</p>
      </> : <p className="desktop-context-unknown">Current context unknown</p>}
    </section>
    <section className="desktop-chat-sources">
      <header>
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
  </>;
}
