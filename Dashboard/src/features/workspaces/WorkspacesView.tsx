import { useCallback, useEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from "react";
import type { CoreApi } from "../../shared/api/coreApi";
import { WorkspaceCanvas } from "./WorkspaceCanvas";
import { WorkPicker } from "../work/WorkPicker";
import type { WorkspaceRecord, WorkspaceTemplate } from "./types";

interface WorkspacesViewProps {
  coreApi: CoreApi;
  workspaceId: string | null;
  onWorkspaceRouteChange: (workspaceId: string | null) => void;
  projects?: { id?: unknown; name?: unknown }[];
  fixedProject?: { id: string; name: string };
}

export function WorkspacesView({ coreApi, workspaceId, onWorkspaceRouteChange, projects = [], fixedProject }: WorkspacesViewProps) {
  const isEmbeddedWorkspace = useMemo(
    () => new URLSearchParams(window.location.search).get("embed") === "workspace",
    []
  );
  const [projectId, setProjectId] = useState(() => {
    const value = new URLSearchParams(window.location.search).get("projectId");
    return fixedProject?.id || value?.trim() || "";
  });
  const desktop = Boolean(globalThis.window?.__SLOPPY_CONFIG__?.desktopConnectionManaged && !isEmbeddedWorkspace);
  const [grid, setGrid] = useState(false);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const [createError, setCreateError] = useState("");
  const generation = useRef(0);
  const [workspaces, setWorkspaces] = useState<WorkspaceRecord[]>([]);
  const [templates, setTemplates] = useState<WorkspaceTemplate[]>([]);
  const [query, setQuery] = useState("");
  const [createOpen, setCreateOpen] = useState(() => new URLSearchParams(window.location.search).get("new") === "canvas");
  const [title, setTitle] = useState("");
  const [templateId, setTemplateId] = useState("");
  const [loading, setLoading] = useState(true);
  const [openIds, setOpenIds] = useState<string[]>([]);
  const createButtonRef = useRef<HTMLButtonElement | null>(null);
  const createDialogRef = useRef<HTMLElement | null>(null);

  const tabRefs = useRef(new Map<string, HTMLButtonElement>());

  const refresh = useCallback(async () => {
    const revision = ++generation.current;
    setLoading(true);
    setError("");
    try {
      const [workspaceItems, templateItems] = await Promise.all([
        coreApi.fetchWorkspaces((!desktop || fixedProject) && projectId ? { projectId } : undefined),
        coreApi.fetchWorkspaceTemplates()
      ]);
      if (revision !== generation.current) return;
      setWorkspaces(workspaceItems as unknown as WorkspaceRecord[]);
      setTemplates(templateItems as unknown as WorkspaceTemplate[]);
    } catch {
      if (revision === generation.current) setError("Could not load canvases.");
    } finally { if (revision === generation.current) setLoading(false); }
  }, [coreApi, projectId, desktop, fixedProject?.id]);

  useEffect(() => {
    void refresh();
    return () => { generation.current++; };
  }, [refresh]);

  useEffect(() => {
    if (fixedProject) return;
    document.body.classList.add("workspace-native-route");
    return () => document.body.classList.remove("workspace-native-route");
  }, [fixedProject?.id]);

  const closeCreateDialog = useCallback(() => {
    if (saving) return;
    setCreateError("");
    setTitle("");
    setTemplateId("");
    setCreateOpen(false);
    window.requestAnimationFrame(() => createButtonRef.current?.focus());
  }, [saving]);

  const handleCreateDialogKeyDown = (event: ReactKeyboardEvent<HTMLElement>) => {
    if (event.key === "Escape") {
      event.preventDefault();
      closeCreateDialog();
      return;
    }
    if (event.key !== "Tab") return;
    const focusable = [...(createDialogRef.current?.querySelectorAll<HTMLElement>(
      "button:not([disabled]), input:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex='-1'])"
    ) || [])];
    if (!focusable.length) return;
    const first = focusable[0];
    const last = focusable[focusable.length - 1];
    if (event.shiftKey && document.activeElement === first) {
      event.preventDefault();
      last.focus();
    } else if (!event.shiftKey && document.activeElement === last) {
      event.preventDefault();
      first.focus();
    }
  };

  const selectedWorkspace = workspaces.find((workspace) => workspace.id === workspaceId) || null;
  const visibleIds = selectedWorkspace && !openIds.includes(selectedWorkspace.id)
    ? [...openIds, selectedWorkspace.id]
    : openIds;
  const openWorkspaces = visibleIds
    .map((id) => workspaces.find((workspace) => workspace.id === id))
    .filter((workspace): workspace is WorkspaceRecord => Boolean(workspace));

  useEffect(() => {
    if (!isEmbeddedWorkspace && selectedWorkspace) {
      const { id } = selectedWorkspace;
      setOpenIds((ids) => ids.includes(id) ? ids : [...ids, id]);
    }
  }, [isEmbeddedWorkspace, selectedWorkspace]);

  const openWorkspace = (id: string) => {
    if (!isEmbeddedWorkspace) {
      setOpenIds((ids) => ids.includes(id) ? ids : [...ids, id]);
    }
    onWorkspaceRouteChange(id);
  };

  const closeWorkspace = (id: string, restoreFocus = false) => {
    const index = openWorkspaces.findIndex((workspace) => workspace.id === id);
    const neighbor = openWorkspaces[index + 1] ?? openWorkspaces[index - 1];
    setOpenIds((ids) => ids.filter((openId) => openId !== id));
    if (workspaceId === id) onWorkspaceRouteChange(neighbor?.id ?? null);
    if (restoreFocus) {
      window.requestAnimationFrame(() => {
        if (neighbor) tabRefs.current.get(neighbor.id)?.focus();
        else createButtonRef.current?.focus();
      });
    }
  };

  const onTabKeyDown = (event: ReactKeyboardEvent<HTMLButtonElement>, index: number) => {
    const length = openWorkspaces.length;
    if (event.key === "Delete") {
      event.preventDefault();
      closeWorkspace(openWorkspaces[index].id, true);
      return;
    }
    let target: number;
    if (event.key === "ArrowRight") target = (index + 1) % length;
    else if (event.key === "ArrowLeft") target = (index - 1 + length) % length;
    else if (event.key === "Home") target = 0;
    else if (event.key === "End") target = length - 1;
    else return;
    event.preventDefault();
    const id = openWorkspaces[target].id;
    openWorkspace(id);
    tabRefs.current.get(id)?.focus();
  };

  const filtered = useMemo(() => {
    const normalized = query.trim().toLowerCase();
    return workspaces.filter((workspace) =>
      (!desktop || (workspace.projectId || "") === projectId) &&
      (!normalized || `${workspace.title} ${workspace.description}`.toLowerCase().includes(normalized)));
  }, [query, workspaces, projectId, desktop]);

  const createWorkspace = async () => {
    if (saving) return;
    setSaving(true);
    setCreateError("");
    const normalizedTitle = title.trim() || "Untitled workspace";
    const created = await coreApi.createWorkspace({
      title: normalizedTitle,
      templateId: templateId || undefined,
      projectId: projectId || selectedWorkspace?.projectId || undefined
    }).catch(() => null) as unknown as WorkspaceRecord | null;
    setSaving(false);
    if (!created?.id) { setCreateError("Could not create this canvas. Try again."); return; }
    setQuery("");
    setWorkspaces((items) => [created, ...items]);
    setTitle("");
    setTemplateId("");
    setCreateOpen(false);
    openWorkspace(created.id);
  };

  if (isEmbeddedWorkspace && selectedWorkspace) {
    return (
      <WorkspaceCanvas
        coreApi={coreApi}
        workspace={selectedWorkspace}
        templates={templates}
        onBack={() => { onWorkspaceRouteChange(null); void refresh(); }}
        showsBackButton={false}
      />
    );
  }

  return (
    <>
      {openWorkspaces.length > 0 && (
        <div className="workspace-tabs">
          <div className="workspace-tab-list" role="tablist" aria-label="Open canvases">
            {openWorkspaces.map((workspace, index) => {
              const isSelected = workspace.id === workspaceId;
              return (
                <div className={isSelected ? "workspace-tab is-selected" : "workspace-tab"} role="presentation" key={workspace.id}>
                  <button
                    className="workspace-tab-title"
                    id={`workspace-tab-${workspace.id}`}
                    type="button"
                    role="tab"
                    aria-selected={isSelected}
                    aria-controls={`workspace-panel-${workspace.id}`}
                    tabIndex={isSelected || (!selectedWorkspace && index === 0) ? 0 : -1}
                    title={workspace.title}
                    ref={(button) => {
                      if (button) tabRefs.current.set(workspace.id, button);
                      else tabRefs.current.delete(workspace.id);
                    }}
                    onClick={() => openWorkspace(workspace.id)}
                    onKeyDown={(event) => onTabKeyDown(event, index)}
                  >
                    {workspace.title}
                  </button>
                  <button
                    className="workspace-tab-close"
                    type="button"
                    tabIndex={-1}
                    aria-label={`Close ${workspace.title}`}
                    onClick={() => closeWorkspace(workspace.id, true)}
                  >
                    <span className="material-symbols-rounded" aria-hidden="true">close</span>
                  </button>
                </div>
              );
            })}
          </div>
          {selectedWorkspace && (
            <button
              className="workspace-tab-new"
              type="button"
              ref={createButtonRef}
              onClick={() => setCreateOpen(true)}
              aria-label="New canvas"
              title="New canvas"
            >
              <span className="material-symbols-rounded" aria-hidden="true">add</span>
            </button>
          )}
        </div>
      )}
      {!isEmbeddedWorkspace && openWorkspaces.map((workspace) => (
        <section
          className="workspace-tab-panel"
          role="tabpanel"
          key={workspace.id}
          id={`workspace-panel-${workspace.id}`}
          aria-labelledby={`workspace-tab-${workspace.id}`}
          hidden={workspace.id !== workspaceId}
        >
          <WorkspaceCanvas
            coreApi={coreApi}
            workspace={workspace}
            templates={templates}
            onBack={() => { onWorkspaceRouteChange(null); void refresh(); }}
            isActive={workspace.id === workspaceId && !createOpen}
          />
        </section>
      ))}
      {!selectedWorkspace && (
    <main className="workspaces-page" data-testid="workspaces-gallery">
      <header className="workspaces-page-header">
        <div className="workspaces-title-group">
          <span className="workspaces-app-icon material-symbols-rounded" aria-hidden="true">space_dashboard</span>
          <div>
            <h1>{fixedProject ? "Project Canvases" : desktop ? "Canvases" : projectId ? "Project Workspaces" : "Workspaces"}</h1>
            {fixedProject && <span>Canvases in {fixedProject.name}</span>}
            {desktop && !fixedProject && <WorkPicker label="Canvases in" value={projectId} onChange={(value) => { setProjectId(value); setQuery(""); }}
              options={[{ id: "", label: "Personal" }, ...projects.map((item) => ({ id: String(item.id), label: String(item.name || item.id) }))]} />}
            <p>
              {projectId
                ? "Canvases connected to this project"
                : "Shared canvases for you and your agents"}
            </p>
          </div>
        </div>
        <button
          className="workspace-primary-button"
          type="button"
          ref={createButtonRef}
          onClick={() => setCreateOpen(true)}
          data-testid="workspace-create-button"
        >
          <span className="material-symbols-rounded" aria-hidden="true">add</span> {desktop ? "New Canvas" : "New Workspace"}
        </button>
      </header>

      <section className="workspaces-command-row">
        <label className="workspaces-search">
          <span className="material-symbols-rounded" aria-hidden="true">search</span>
          <span className="visually-hidden">Search workspaces</span>
          <input
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            placeholder={desktop ? "Search canvases" : "Search"}
            aria-label={desktop ? "Search canvases" : "Search workspaces"}
          />
          {query && (
            <button type="button" onClick={() => setQuery("")} aria-label="Clear search">
              <span className="material-symbols-rounded" aria-hidden="true">cancel</span>
            </button>
          )}
        </label>
        {desktop ? <div className="desktop-canvas-controls" role="group" aria-label="Canvas layout">
          <span>{filtered.length}</span>
          <button type="button" aria-label="Refresh canvases" disabled={loading} onClick={() => void refresh()}>
            <span className="material-symbols-rounded" aria-hidden="true">refresh</span>
          </button>
          <span>Canvas layout</span>
          {[false, true].map((mode) => <button key={String(mode)} type="button" aria-label={mode ? "Grid" : "List"}
            aria-pressed={grid === mode} onClick={() => setGrid(mode)}>
            <span className="material-symbols-rounded" aria-hidden="true">{mode ? "grid_view" : "view_list"}</span>
          </button>)}
        </div> : <span className="workspaces-count">{filtered.length} {filtered.length === 1 ? "workspace" : "workspaces"}</span>}
      </section>

      {error ? <p role="alert">{error} <button type="button" onClick={() => void refresh()}>Retry</button></p> : loading ? (
        <div className="workspace-loading">Loading workspaces…</div>
      ) : filtered.length === 0 ? (
        <section className="workspaces-empty">
          <div className="workspaces-empty-visual">
            <span className="material-symbols-rounded" aria-hidden="true">{desktop ? "grid_view" : "gesture"}</span>
            <i /><i /><i />
          </div>
          <h2>{desktop ? query ? "No matching canvases" : "No Canvases" : "No Workspaces"}</h2>
          <p>Create a blank canvas or start from a template. Your agents can build on it with you.</p>
          <button className="workspace-primary-button" type="button" onClick={() => setCreateOpen(true)}>{desktop ? "Create Canvas" : "Create Workspace"}</button>
        </section>
      ) : (
        <section className={`workspaces-grid${grid ? " desktop-canvas-grid" : ""}`} aria-label="Workspaces">
          {filtered.map((workspace) => (
            <button
              className="workspace-card"
              type="button"
              key={workspace.id}
              onClick={() => openWorkspace(workspace.id)}
              data-testid={`workspace-card-${workspace.id}`}
            >
              <div className="workspace-card-cover">
                <span className="workspace-card-paper workspace-card-paper-primary" />
                <span className="workspace-card-paper workspace-card-paper-secondary" />
                <span className="workspace-card-paper workspace-card-paper-tertiary" />
                <span className="workspace-card-revision">r{workspace.revision}</span>
              </div>
              <div className="workspace-card-copy">
                <strong title={workspace.title}>{workspace.title}</strong>
                <p>{workspace.description || "Open canvas"}</p>
                <span><span className="material-symbols-rounded" aria-hidden="true">schedule</span> Updated {new Date(workspace.updatedAt).toLocaleDateString()}</span>
              </div>
            </button>
          ))}
        </section>
      )}

      </main>)}
      {createOpen && (
        <div className="workspace-modal-backdrop" role="presentation" onMouseDown={closeCreateDialog}>
          <section
            className="workspace-create-modal"
            role="dialog"
            aria-modal="true"
            aria-labelledby="create-workspace-title"
            ref={createDialogRef}
            onKeyDown={handleCreateDialogKeyDown}
            onMouseDown={(event) => event.stopPropagation()}
            data-testid="workspace-create-dialog"
          >
            <header>
              <div>
                <span className="workspace-sheet-icon material-symbols-rounded" aria-hidden="true">dashboard_customize</span>
                <div>
                  <h2 id="create-workspace-title">{desktop ? "New Canvas" : "New Workspace"}</h2>
                  <p>Choose a starting point for your canvas.</p>
                </div>
              </div>
              <button className="workspace-icon-button" type="button" onClick={closeCreateDialog} aria-label="Close">
                <span className="material-symbols-rounded" aria-hidden="true">close</span>
              </button>
            </header>
            <label className="workspace-name-field" htmlFor="workspace-name-input">
              <span>Name</span>
              <input
                id="workspace-name-input"
                autoFocus
                value={title}
                onChange={(event) => setTitle(event.target.value)}
                placeholder="Untitled Workspace"
                onKeyDown={(event) => {
                  if (event.key === "Enter") void createWorkspace();
                }}
              />
            </label>
            <div className="workspace-template-picker">
              <span>Start from</span>
              <button className={!templateId ? "active" : ""} type="button" onClick={() => setTemplateId("")}>
                <span className="material-symbols-rounded" aria-hidden="true">crop_square</span>
                <span><strong>Blank Canvas</strong><small>Start with an empty workspace</small></span>
              </button>
              {templates.map((template) => (
                <button className={templateId === template.id ? "active" : ""} type="button" key={template.id} onClick={() => setTemplateId(template.id)}>
                  <span className="material-symbols-rounded" aria-hidden="true">space_dashboard</span>
                  <span><strong>{template.title}</strong><small>{template.description || template.category}</small></span>
                </button>
              ))}
            </div>
            {createError && <p role="alert">{createError}</p>}
            <footer>
              <button className="workspace-button" type="button" onClick={closeCreateDialog}>Cancel</button>
              <button className="workspace-primary-button" type="button" disabled={saving} onClick={() => void createWorkspace()}>
                {saving ? "Creating…" : desktop ? "Create Canvas" : "Create Workspace"}
              </button>
            </footer>
          </section>
        </div>
      )}
    </>
  );
}
