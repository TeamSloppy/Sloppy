import React, { useEffect, useId, useRef, useState } from "react";
import { fetchProjectWorkingTreeSourceControl } from "../../api";
import { attachDesktopField } from "./desktopField";

const starters = [
  { title: "Explore and understand code", icon: "travel_explore", color: "blue", draft: "Explore this project and explain how it is structured." },
  { title: "Build a new feature, app, or tool", icon: "handyman", color: "blue", draft: "Help me build a new feature in this project." },
  { title: "Review code and suggest changes", icon: "published_with_changes", color: "indigo", draft: "Review this project's code and suggest improvements." },
  { title: "Fix issues and failures", icon: "bug_report", color: "orange", draft: "Find and fix the current issues in this project." }
] as const;

export function DesktopWorkIcon({ name }: { name: string }) {
  return <span className="material-symbols-rounded" aria-hidden="true">{name}</span>;
}

export function DesktopModePicker({ onWork }: { onWork?: () => void }) {
  return <div className="desktop-mode-picker" role="group" aria-label="Workspace mode">
    <button type="button" aria-label="Work" title="Work" aria-pressed={!onWork} onClick={onWork} disabled={!onWork}>
      <DesktopWorkIcon name="work_outline" />
    </button>
    <button type="button" aria-label="Browse" title="Browse" onClick={() => window.sloppyDesktop?.openBrowser()}>
      <DesktopWorkIcon name="language" />
    </button>
  </div>;
}

function DesktopChatField() {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => attachDesktopField(ref.current, 720), []);
  return <canvas ref={ref} className="desktop-chat-field" aria-hidden="true" />;
}

export function DesktopChatGreeting({ name, canDraft, onDraft, notice, projectPicker }: {
  name: string;
  canDraft: boolean;
  onDraft?: (prompt: string) => void;
  projectPicker?: React.ReactNode;
  notice?: string;
}) {
  return <div className="desktop-work-greeting">
    <DesktopChatField />
    <span className="desktop-chat-greeting-logo" aria-hidden="true" />
    <div className="desktop-greeting-title">
      <h2>What should we do in {projectPicker ? <span className="visually-hidden">{name}?</span> : <span>{name}?</span>}</h2>
      {projectPicker && <>{projectPicker}<span aria-hidden="true">?</span></>}
    </div>
    <div className="desktop-work-starters">
      {starters.map((starter) => <button key={starter.title} type="button" disabled={!canDraft} onClick={() => onDraft?.(starter.draft)}>
        <span className={`desktop-starter-${starter.color}`}><DesktopWorkIcon name={starter.icon} /></span>
        {starter.title}
      </button>)}
    </div>
    {notice && <p className="desktop-work-empty-notice">{notice}</p>}
  </div>;
}

function ProjectChanges({ id, onOpen }: { id: string; onOpen: () => void }) {
  const [expanded, setExpanded] = useState(false);
  const [summary, setSummary] = useState("");
  useEffect(() => {
    if (!expanded) return;
    let active = true;
    setSummary("");
    void fetchProjectWorkingTreeSourceControl(id).then(result => {
      if (!active) return;
      if (!result) setSummary("Could not read the working tree.");
      else if (!result.isRepository) setSummary("This folder is not a Git repository.");
      else setSummary([result.branch, "+" + Number(result.linesAdded || 0), "−" + Number(result.linesDeleted || 0)].filter(Boolean).join("  "));
    }).catch(() => { if (active) setSummary("Could not read the working tree."); });
    return () => { active = false; };
  }, [expanded, id]);
  return <section className="desktop-inspector-card desktop-project-changes">
    <details onToggle={event => setExpanded(event.currentTarget.open)}>
      <summary className="desktop-inspector-card-header"><DesktopWorkIcon name="difference" /><span>Changes</span>
        <DesktopWorkIcon name="expand_more" /></summary>
      <div className="desktop-project-changes-body">
        <p role="status">{summary || "Reading working tree…"}</p>
        <button type="button" onClick={onOpen}>Review in Work</button>
      </div>
    </details>
  </section>;
}

export function DesktopWorkInspector({ server, project, projectId, contextHost, tools, navigation, repository, contextFallback,
  openReview, openTerminal }: {
  server: string;
  project: string;
  projectId?: string | null;
  openReview?: () => void;
  openTerminal?: () => void;
  contextHost?: React.Ref<HTMLDivElement>;
  contextFallback?: React.ReactNode;
  tools?: React.ReactNode;
  navigation?: React.ReactNode;
  repository?: string;
}) {
  const [compactOpen, setCompactOpen] = useState(false);
  const bodyId = useId();
  const compactToggle = useRef<HTMLButtonElement>(null);
  const instance = window.__SLOPPY_CONFIG__?.desktopInstance;
  const url = new URL(server);
  const local = ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
  return <aside className="desktop-work-inspector" aria-label="Workspace context" onKeyDown={(event) => {
    if (event.key === "Escape" && compactOpen && !event.defaultPrevented && compactToggle.current?.getClientRects().length) {
      setCompactOpen(false);
      compactToggle.current.focus();
      event.stopPropagation();
    }
  }}>
    <header>
      {tools && <details className="desktop-work-tools">
        <summary aria-label="Workspace tools"><DesktopWorkIcon name="add" /><span>Tools</span><DesktopWorkIcon name="expand_more" /></summary>
        <div className="desktop-work-tools-menu" onClick={(event) => {
          if ((event.target as HTMLElement).closest("button")) event.currentTarget.closest("details")?.removeAttribute("open");
        }}>{tools}</div>
      </details>}
      <span>Workspace</span>
      <button ref={compactToggle} type="button" className="desktop-inspector-toggle" aria-label="Workspace details"
        aria-controls={bodyId} aria-expanded={compactOpen} onClick={() => setCompactOpen(!compactOpen)}>
        <DesktopWorkIcon name="info" />
      </button>
    </header>
    <div id={bodyId} className="desktop-work-inspector-body" data-compact-open={compactOpen}>
      {navigation}
      <section className="desktop-inspector-card desktop-inspector-environment" aria-label="Environment">
        <header className="desktop-inspector-card-header"><h2>Environment</h2></header>
        <div className="desktop-inspector-environment-row">
          <DesktopWorkIcon name="computer" />
          <div><p title={instance || server}>{instance || (local ? "Local" : url.hostname)}</p>
            {!instance && (local || url.port) && <small>{url.host}</small>}</div>
        </div>
        {projectId && <div className="desktop-inspector-environment-row">
          <DesktopWorkIcon name="folder_open" />
          <div><p title={project}>{project}</p>
            {repository && <small className="desktop-inspector-path" title={repository} dir="ltr">{repository}</small>}</div>
        </div>}
        {projectId && openTerminal && <button className="desktop-project-terminal" type="button" onClick={openTerminal}>
          <DesktopWorkIcon name="terminal" />Open project terminal
        </button>}
      </section>
      {projectId && openReview && <ProjectChanges key={projectId} id={projectId} onOpen={openReview} />}
      {contextHost && <div ref={contextHost} className="desktop-chat-context" />}
      {contextFallback && <div className="desktop-project-fallback desktop-chat-context">{contextFallback}</div>}
    </div>
  </aside>;
}
