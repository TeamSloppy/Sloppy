import { useEffect, useMemo, useState } from "react";
import type { CSSProperties } from "react";
import { sandboxedArtifactDocument } from "../../shared/ui/sandboxedArtifactDocument";
import ReactMarkdown from "react-markdown";

type AnyRecord = Record<string, any>;
type WidgetLoadState = "idle" | "loading" | "ready" | "broken";

interface ArtifactsViewProps {
  artifactId?: string | null;
  navigate?: (id: string | null) => void;
  coreApi: {
    fetchArtifacts: () => Promise<AnyRecord[]>;
    fetchArtifact: (id: string) => Promise<AnyRecord | null>;
    fetchArtifactFile: (id: string, signal?: AbortSignal) => Promise<Blob | null>;
    fetchArtifactMetadata: (id: string) => Promise<AnyRecord | null>;
    fetchWidgetArtifact: (id: string) => Promise<AnyRecord | null>;
  };
}

export function ArtifactsView({ coreApi, artifactId, navigate }: ArtifactsViewProps) {
  const [query, setQuery] = useState("");
  const [filter, setFilter] = useState("all");
  return artifactId
    ? <ArtifactDetailView key={artifactId} artifactId={artifactId} coreApi={coreApi} navigate={navigate} />
    : <ArtifactListView coreApi={coreApi} navigate={navigate} query={query} setQuery={setQuery} filter={filter} setFilter={setFilter} />;
}

function ArtifactDetailView({ artifactId, coreApi, navigate }: ArtifactsViewProps & { artifactId: string }) {
  const [widget, setWidget] = useState<AnyRecord | null>(null);
  const [metadata, setMetadata] = useState<AnyRecord | null>(null);
  const [text, setText] = useState<string | null>(null);
  const [image, setImage] = useState("");
  const [error, setError] = useState("");
  const [revision, setRevision] = useState(0);

  useEffect(() => {
    const abort = new AbortController();
    let url = "";
    setWidget(null);
    setMetadata(null);
    setError("");
    async function load() {
      const meta = await coreApi.fetchArtifactMetadata(artifactId).catch(() => null);
      if (abort.signal.aborted) return;
      setMetadata(meta);
      if (meta?.kind === "image") {
        const file = await coreApi.fetchArtifactFile(artifactId, abort.signal);
        if (abort.signal.aborted) return;
        if (!file) throw new Error("Image unavailable.");
        url = URL.createObjectURL(file);
        setImage(url);
      } else if (meta && meta.kind !== "widget") {
        const result = await coreApi.fetchArtifact(artifactId);
        if (abort.signal.aborted) return;
        if (typeof result?.content !== "string") throw new Error("Document unavailable.");
        setText(result.content);
      } else {
        const result = await coreApi.fetchWidgetArtifact(artifactId);
        if (abort.signal.aborted) return;
        if (!result?.html) throw new Error("Visual unavailable.");
        setWidget(result);
      }
    }
    void load().catch((cause) => { if (!abort.signal.aborted) setError(cause?.message || "Artifact unavailable."); });
    return () => { abort.abort(); if (url) URL.revokeObjectURL(url); };
  }, [artifactId, coreApi, revision]);

  return (
    <section className="artifacts-view artifact-detail-view">
      <header className="artifacts-header">
        <div>
          <a href="/artifacts" className="agent-chat-technical-link"
            onClick={navigate ? (event) => { event.preventDefault(); navigate(null); } : undefined}>← All artifacts</a>
          <h1>{String(metadata?.title || "Artifact")}</h1>
        </div>
        <span className="artifact-detail-id">{artifactId}</span>
      </header>
      {metadata?.previewText && widget ? <p className="artifact-detail-summary">{String(metadata.previewText)}</p> : null}
      {error ? <p className="app-status-text" role="alert">{error} <button type="button" onClick={() => setRevision(revision + 1)}>Retry</button></p> : null}
      {!widget && !error && !image && text === null ? <p className="placeholder-text">Loading artifact…</p> : null}
      {image && <img className="artifact-detail-image" src={image} alt={metadata?.title || "Artifact"} />}
      {text !== null && <article className="artifact-document">
        {metadata?.mediaType?.startsWith("text/markdown") || metadata?.kind === "markdown"
          ? <ReactMarkdown skipHtml components={{ img: ({alt}) => <span>{alt}</span> }}>{text}</ReactMarkdown> : <pre>{text}</pre>}
      </article>}
      {widget?.html ? (
        <iframe
          className="artifact-detail-frame"
          title="Web visual"
          sandbox="allow-scripts"
          srcDoc={sandboxedArtifactDocument(String(widget.html))}
        />
      ) : null}
    </section>
  );
}

function ArtifactListView({ coreApi, navigate, query, setQuery, filter, setFilter }: ArtifactsViewProps & {
  query: string; setQuery: (value: string) => void; filter: string; setFilter: (value: string) => void;
}) {
  const desktop = Boolean(window.__SLOPPY_CONFIG__?.desktopConnectionManaged);
  const [artifacts, setArtifacts] = useState<AnyRecord[]>([]);
  const [reload, setReload] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");

  useEffect(() => {
    let cancelled = false;
    setLoading(true);
    setError("");
    coreApi.fetchArtifacts()
      .then((items) => {
        if (!cancelled) {
          setArtifacts(items);
        }
      })
      .catch((err) => {
        if (!cancelled) {
          setError(err?.message || "Artifacts are unavailable.");
        }
      })
      .finally(() => {
        if (!cancelled) {
          setLoading(false);
        }
      });
    return () => {
      cancelled = true;
    };
  }, [coreApi, reload]);

  const results = useMemo(() => artifacts.filter((item) =>
    [item.title, item.id, item.kind, item.previewText].join(" ").toLowerCase().includes(query.trim().toLowerCase())), [artifacts, query]);
  const widgets = results.filter((item) => item.kind === "widget");
  const documents = results.filter((item) => item.kind !== "widget");
  const visibleCount = filter === "widgets" ? widgets.length : filter === "documents" ? documents.length : results.length;

  return (
    <section className="artifacts-view">
      <header className="artifacts-header">
        <h1>Artifacts</h1>
        {desktop && <button className="desktop-artifact-refresh" type="button" aria-label="Refresh artifacts" disabled={loading} onClick={() => setReload(reload + 1)}>
          <span className="material-symbols-rounded" aria-hidden="true">refresh</span>
        </button>}
        {(!desktop || artifacts.length > 0) && <div className="artifacts-filters" role="group" aria-label="Artifact filters">
          <button type="button" className={filter === "all" ? "active" : ""} onClick={() => setFilter("all")}>All</button>
          <button type="button" className={filter === "documents" ? "active" : ""} onClick={() => setFilter("documents")}>Documents</button>
          <button type="button" className={filter === "widgets" ? "active" : ""} onClick={() => setFilter("widgets")}>Widgets</button>
        </div>}
      </header>
      {desktop && <input type="search" aria-label="Search artifacts" placeholder="Search artifacts" value={query} onChange={(event) => setQuery(event.target.value)} />}
      {loading ? <p className="placeholder-text">Loading artifacts...</p> : null}
      {error ? <p className="app-status-text">{error}</p> : null}
      {!loading && !error && visibleCount === 0 ? (
        window.__SLOPPY_CONFIG__?.desktopConnectionManaged ? (
          <div className="desktop-artifacts-empty">
            <span className="material-symbols-rounded" aria-hidden="true">file_copy</span>
            <strong>{query || artifacts.length ? "No matching artifacts" : "No artifacts yet"}</strong>
            <p>{query || artifacts.length ? "Check your search and filters." : "Files from chats will appear here."}</p>
          </div>
        ) : <p className="placeholder-text">No artifacts yet.</p>
      ) : null}
      {!loading && !error && documents.length > 0 && filter !== "widgets" ? (
        <section className="artifacts-section" aria-label="Documents">
          <h2>Documents <span>{documents.length}</span></h2>
          <div className="artifacts-document-list">
            {documents.map((artifact) => <DocumentRow key={artifact.id} artifact={artifact} navigate={navigate} />)}
          </div>
        </section>
      ) : null}
      {!loading && !error && widgets.length > 0 && filter !== "documents" ? (
        <section className="artifacts-section" aria-label="Widgets">
          <h2>Widgets <span>{widgets.length}</span></h2>
          <div className="artifacts-grid">
            {widgets.map((artifact) => <ArtifactCard key={artifact.id} artifact={artifact} coreApi={coreApi} navigate={navigate} />)}
          </div>
        </section>
      ) : null}
    </section>
  );
}

function DocumentRow({ artifact, navigate }: { artifact: AnyRecord; navigate?: ArtifactsViewProps["navigate"] }) {
  const title = String(artifact?.title || artifact?.id || "Document");
  const id = String(artifact?.id || "");
  return (
    <a className="artifact-document-row" href={`/artifacts/${encodeURIComponent(id)}`}
      onClick={navigate ? (event) => { event.preventDefault(); navigate(id); } : undefined}>
      <span className="material-symbols-rounded" aria-hidden="true">description</span>
      <div>
        <strong>{title}</strong>
        {id && id !== title ? <small>{id}</small> : null}
      </div>
      <span className="artifact-document-kind">{String(artifact?.kind || "document")}</span>
    </a>
  );
}

function ArtifactCard({ artifact, coreApi, navigate }: ArtifactsViewProps & { artifact: AnyRecord }) {
  const [widgetState, setWidgetState] = useState<WidgetLoadState>("idle");
  const [widget, setWidget] = useState<AnyRecord | null>(null);
  const [widgetError, setWidgetError] = useState("");

  useEffect(() => {
    let cancelled = false;
    if (artifact?.kind !== "widget" || !artifact?.id) {
      setWidgetState("idle");
      setWidget(null);
      setWidgetError("");
      return () => {
        cancelled = true;
      };
    }
    setWidgetState("loading");
    setWidget(null);
    setWidgetError("");
    coreApi.fetchWidgetArtifact(String(artifact.id))
      .then((payload) => {
        if (cancelled) {
          return;
        }
        if (!payload) {
          setWidgetState("broken");
          setWidgetError("Widget content is unavailable.");
          return;
        }
        setWidget(payload);
        setWidgetState("ready");
      })
      .catch((err) => {
        if (cancelled) {
          return;
        }
        setWidgetState("broken");
        setWidgetError(err?.message || "Widget failed to load.");
      });
    return () => {
      cancelled = true;
    };
  }, [artifact?.id, artifact?.kind, coreApi]);

  const width = normalizeDimension(widget?.width || artifact?.widget?.width, 160);
  const height = normalizeDimension(widget?.height || artifact?.widget?.height, 120);
  const previewStyle = {
    "--artifact-preview-width": String(width),
    "--artifact-preview-height": String(height)
  } as CSSProperties;
  const title = String(artifact?.title || artifact?.id || "Artifact");
  const kind = String(artifact?.kind || "artifact");
  const artifactId = typeof artifact?.id === "string" ? artifact.id : "";
  const description = artifactId ? `ID: ${artifactId}` : "Interactive widget artifact";

  return (
    <article className="artifact-card skill-card hover-levitate">
      <div className="skill-card-header">
        <h4 className="skill-name">{title}</h4>
        <span className="skill-owner">{kind}</span>
      </div>
      <div className="artifact-preview" style={previewStyle}>
        {artifact.kind === "widget" && widgetState === "loading" ? (
          <span className="artifact-preview-state artifact-preview-state--loading">Loading widget...</span>
        ) : null}
        {artifact.kind === "widget" && widgetState === "broken" ? (
          <span className="artifact-preview-state artifact-preview-state--broken">{widgetError || "Widget failed to load."}</span>
        ) : null}
        {artifact.kind === "widget" && widgetState === "ready" && widget?.html ? (
          <iframe title={artifact.title || artifact.id} sandbox="allow-scripts" srcDoc={sandboxedArtifactDocument(String(widget.html))} />
        ) : null}
      </div>
      <p className="skill-description artifact-card-description">{description}</p>
      <div className="skill-card-footer artifact-card-footer">
        <span className="skill-installs artifact-card-meta">{artifactId || "No identifier"}</span>
        {artifactId ? <a href={`/artifacts/${encodeURIComponent(artifactId)}`}
          onClick={navigate ? (event) => { event.preventDefault(); navigate(artifactId); } : undefined}>Open</a> : null}
      </div>
    </article>
  );
}

function normalizeDimension(value: unknown, fallback: number) {
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed <= 0) {
    return fallback;
  }
  return Math.round(parsed);
}
