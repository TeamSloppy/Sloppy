import { useEffect, useState } from "react";
import type { CoreApi } from "../../shared/api/coreApi";
import { readImage, pastedCard, type CardType } from "./brainstorm";

type Material = { type: CardType; data: Record<string, unknown> };

export function CanvasMaterials({ api, project, onAdd, close }: {
  api: CoreApi; project?: string | null; onAdd: (material: Material) => void; close: () => void;
}) {
  const [query, setQuery] = useState("");
  const [paths, setPaths] = useState<string[]>([]);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    let active = true;
    if (!project) return;
    const timer = setTimeout(async () => {
      const files = await api.searchProjectFiles(project, query, 100).catch(() => null);
      if (!active) return;
      setPaths((files || []).filter(file => file.type === "file")
        .map(file => String(file.path)).filter(path => /\.(md|txt|tsv|png|jpe?g|gif|webp)$/i.test(path)));
      setError(files ? "" : "Could not list project files.");
    }, 150);
    return () => { active = false; clearTimeout(timer); };
  }, [api, project, query]);

  async function addFile(file: File | string) {
    setBusy(true);
    try {
      const title = typeof file === "string" ? file : file.name;
      let text: string;
      let image: string | undefined;
      if (typeof file === "string") {
        const result = await api.fetchProjectFileContent(project!, file);
        if (!result) throw new Error("Could not read the project file.");
        if (result.imageData) image = "data:" + result.mediaType + ";base64," + result.imageData;
        text = String(result.content ?? "");
      } else if (file.type.startsWith("image/")) {
        image = await readImage(file);
        text = "";
      } else {
        if (file.size > 2 * 1024 * 1024) throw new Error("Choose a smaller document.");
        text = await file.text();
      }
      if (image && image.length > 2800000) throw new Error("Choose an image smaller than 2 MB.");
      if (image) onAdd({ type: "image", data: { title, url: image } });
      else if (/\.tsv$/i.test(title)) onAdd(pastedCard(text));
      else onAdd({ type: "document", data: { title, text } });
      close();
    } catch (e) { setError(e instanceof Error ? e.message : "Import failed."); }
    finally { setBusy(false); }
  }
  return <aside className="workspace-inspector canvas-materials" aria-label="Import material">
    <header className="workspace-inspector-header"><strong>Import material</strong>
      <button className="workspace-icon-button" onClick={close} aria-label="Close import">×</button></header>
    <label>From device<input type="file" disabled={busy} accept="image/*,.md,.txt,.tsv" onChange={e => {
      const file = e.target.files?.[0]; if (file) void addFile(file);
    }} /></label>
    {project && <><label>Project files<input value={query} onChange={e => setQuery(e.target.value)} placeholder="Search project files" /></label>
      <div className="workspace-layer-list">{paths.map(path => <button key={path} disabled={busy} onClick={() => void addFile(path)}>{path}</button>)}
      {!paths.length && <small>No matching documents or images.</small>}</div></>}
    {error && <p role="alert">{error}</p>}
  </aside>;
}
