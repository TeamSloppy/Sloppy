import { useEffect, useState } from "react";
import type { CoreApi } from "../../shared/api/coreApi";
import { requestBlob } from "../../shared/api/httpClient";
import { cardType, readImage } from "./brainstorm";
import type { WorkspaceElement, WorkspaceRecord } from "./types";

export function CanvasImage({ card }: { card: WorkspaceElement }) {
  const path = String(card.data.artifactUrl || "");
  const [src, setSrc] = useState("");
  useEffect(() => {
    setSrc("");
    if (!path.startsWith("/v1/artifacts/")) return;
    let active = true;
    let url = "";
    void requestBlob(path).then(blob => {
      if (active && blob) { url = URL.createObjectURL(blob); setSrc(url); }
    }).catch(() => {});
    return () => { active = false; if (url) URL.revokeObjectURL(url); };
  }, [path]);
  const url = src || String(card.data.url || "");
  return url ? <img className="workspace-image" src={url} draggable={false} alt={String(card.data.title || "Canvas image")} /> :
    <small>{path ? "Loading image…" : "Paste an image or choose Import material"}</small>;
}

export function CanvasImagePanel({ api, card, sources, agent, workspace, patch, busy, setBusy, report }: {
  api: CoreApi; card: WorkspaceElement; sources: WorkspaceElement[]; agent: string; workspace: WorkspaceRecord;
  patch: (id: string, fields: Record<string, unknown>) => void;
  busy: boolean; setBusy: (busy: boolean) => void; report: (message: string) => void;
}) {
  const [status, setStatus] = useState<Record<string, unknown> | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [draft, setDraft] = useState(String(card.data.prompt || ""));
  useEffect(() => {
    let active = true;
    void api.fetchImageGenerationStatus().catch(() => null).then(result => {
      if (active) { setStatus(result); setLoaded(true); }
    });
    return () => { active = false; };
  }, [api]);
  const models = (Array.isArray(status?.models) ? status.models : []).filter(model => model.provider === status?.provider);
  const model = models.find(model => model.id === card.data.model) || models.find(model => model.id === status?.model) || models[0];
  const images = sources.filter(item => item.kind === "image");
  const references = images.map(item => String(item.data.artifactUrl || item.data.url || ""));
  const context = sources.filter(item => item.kind !== "image").map(item => item.kind === "table"
    ? JSON.stringify({ columns: item.data.columns, rows: item.data.rows }) : String(item.data.text || item.data.title || ""));
  const prompt = [draft.trim(), ...context].filter(Boolean).join("\n\n");
  const follows = status?.provider === "followAgent";
  const available = status?.enabled && (follows || (status.provider === "codex" ? status.hasCodexConnection : status.hasAnyKey));
  const incompatible = sources.find(item => !["text", "document", "table", "image"].includes(cardType(item)));
  let reason = "";
  if (!loaded) reason = "Checking image provider…";
  else if (follows) reason = "Choose an explicit image provider in Settings to generate from a card.";
  else if (!available) reason = "No image provider is available. Configure image generation in Settings.";
  else if (!agent) reason = "Choose a workspace agent to generate an image.";
  else if (incompatible) reason = cardType(incompatible) + " cannot be used as an image reference.";
  else if (references.some(value => !value || value.startsWith("http:"))) reason = "Image references need an image file or HTTPS URL.";
  else if (model && references.length > model.maxReferenceImages) reason = "This model accepts up to " + model.maxReferenceImages + " image references.";
  async function generate() {
    if (busy || reason || !prompt) return;
    setBusy(true);
    report("Generating image…");
    try {
      const session = await api.createAgentSession(agent, { title: workspace.title, workspaceId: workspace.id, projectId: workspace.projectId || undefined });
      if (!session?.id) throw new Error("Could not start an agent session.");
      const referenceImages = await Promise.all(references.map(async value => {
        if (!value.startsWith("/v1/artifacts/")) return value;
        const blob = await requestBlob(value);
        if (!blob) throw new Error("Could not load a connected image.");
        return readImage(blob);
      }));
      const result = await api.invokeAgentTool(agent, String(session.id), { tool: "images.generate", arguments: {
        prompt, model: model?.id, referenceImages, aspectRatio: card.data.aspectRatio || undefined
      } });
      const data = result?.data as { artifact?: { contentUrl: string; path: string } } | undefined;
      if (!result?.ok || !data?.artifact) throw new Error(String((result?.error as { message?: string })?.message || "Image generation failed."));
      patch(card.id, { artifactUrl: data.artifact.contentUrl, url: "", title: draft || "Generated image" });
      report("Image ready");
    } catch (e) { report(e instanceof Error ? e.message : "Image generation failed."); }
    finally { setBusy(false); }
  }
  return <section className="canvas-image-controls" aria-label="Image generation">
    <textarea aria-label="Image prompt" placeholder="Describe the image…" value={draft} onChange={e => setDraft(e.target.value)}
      onBlur={() => { if (draft !== String(card.data.prompt || "")) patch(card.id, { prompt: draft }); }} />
    <small>References · {sources.map(item => String(item.data.title || item.data.text || cardType(item)).slice(0, 40)).join(", ") || "None"}</small>
    <div><select aria-label="Image model" disabled={!models.length} value={model?.id || ""} onChange={e => patch(card.id, { model: e.target.value })}>
      {!models.length && <option value="">Configured model</option>}{models.map(item => <option key={item.id} value={item.id}>{item.title}</option>)}</select>
    <select aria-label="Aspect ratio" value={String(card.data.aspectRatio || "")} onChange={e => patch(card.id, { aspectRatio: e.target.value })}>
      <option value="">Auto aspect</option>{["square", "landscape", "portrait"].map(value => <option key={value}>{value}</option>)}</select>
    <button className="workspace-button" disabled={busy || Boolean(reason) || !prompt} onClick={() => void generate()}>Generate image</button></div>
    {reason && <small role="status">{reason}</small>}
  </section>;
}
