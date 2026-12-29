import React, { useCallback, useEffect, useImperativeHandle, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import type { CoreApi } from "../../shared/api/coreApi";
import { resolveApiBase } from "../../shared/api/httpClient";
import { AgentChatTab } from "../agents/components/AgentChatTab";
import { ProjectSourceControlDiffPanel, type SourceControlComposeTagPayload } from "../agents/components/ProjectSourceControlDiffPanel";
import { ProjectFilesTab } from "../../views/Projects/ProjectFilesTab";
import { ProjectsView } from "../../views/ProjectsView";
import { WorkProjectChats } from "./WorkProjectChats";
import { WorkPicker } from "./WorkPicker";
import { WorkTerminal } from "./WorkTerminal";
import { DesktopChatGreeting, DesktopModePicker, DesktopWorkInspector } from "./DesktopWorkChrome";
import { DesktopRecents } from "../desktop/DesktopRecents";
import { DesktopDevices } from "../desktop/DesktopDevices";
import type { DesktopContextHost } from "../desktop/DesktopChatContext";
import { closeWorkChat, readWorkState, writeWorkState, type WorkChat, type WorkPanel } from "./workState";
import "./work.css";
import "./desktopComposer.css";

type RecordValue = Record<string, any>;
export type DesktopWorkHandle = {
  refresh: () => void;
  openSession: (agentId: string, sessionId: string) => void;
  openTool: (panel: WorkPanel | "terminal", project: string | null) => void;
  newProjectChat: (project: string | null) => void;
};
type ReviewTag = SourceControlComposeTagPayload & { id: string };
const PANELS: { id: WorkPanel; title: string; icon: string }[] = [
  { id: "files", title: "Files", icon: "folder_open" },
  { id: "kanban", title: "Kanban", icon: "view_kanban" },
  { id: "review", title: "Review", icon: "difference" }
];
const DESKTOP_PANELS: typeof PANELS = [...PANELS,
  { id: "side-chat", title: "Side chat", icon: "forum" },
  { id: "devices", title: "Devices", icon: "devices" }
];

export function DesktopToolItems({ open }: { open: (panel: WorkPanel | "terminal") => void }) {
  return <>
    {DESKTOP_PANELS.map((item) => <button key={item.id} type="button" onClick={() => open(item.id)}>
      <Icon name={item.icon} />{item.title}
    </button>)}
    <button type="button" onClick={() => open("terminal")}><Icon name="terminal" />Terminal</button>
    <button type="button" onClick={() => window.sloppyDesktop?.openBrowser()}><Icon name="language" />Browser</button>
  </>;
}

function Icon({ name }: { name: string }) {
  return <span className="material-symbols-rounded" aria-hidden="true">{name}</span>;
}

// Each open chat owns its stream and draft even while a different tab is visible.
function WorkChatPane({ tab, active, reviewTag, onSessionChange, onReviewTagConsumed, composerExtras, desktopWorkspaceName,
  agentName, projectPicker, incomingDraft, onDraftApplied, desktopContext }: {
  tab: WorkChat;
  active: boolean;
  reviewTag: ReviewTag | null;
  onSessionChange: (tab: WorkChat, sessionId: string) => void;
  onReviewTagConsumed: (key: string, id: string) => void;
  composerExtras: React.ReactNode;
  desktopWorkspaceName?: string;
  agentName?: string;
  projectPicker?: React.ReactNode;
  desktopContext?: DesktopContextHost;
  incomingDraft?: string;
  onDraftApplied?: () => void;
}) {
  const sessionChanged = useCallback((id: string | null) => {
    if (id && id !== tab.sessionId) onSessionChange(tab, id);
  }, [onSessionChange, tab]);
  const tagConsumed = useCallback((id: string) => onReviewTagConsumed(tab.key, id), [onReviewTagConsumed, tab.key]);
  return <div className="work-chat-pane" hidden={!active} role="tabpanel" id={`work-chat-${tab.key}`} aria-label={tab.title}>
    <AgentChatTab agentId={tab.agentId} initialSessionId={tab.sessionId} projectId={tab.projectId}
      desktopWorkspaceName={desktopWorkspaceName}
      desktopAgentName={agentName}
      desktopProjectPicker={projectPicker}
      desktopContext={desktopContext}
      starterPrompt={incomingDraft}
      onStarterPromptApplied={onDraftApplied}
      startBlank={Boolean(desktopWorkspaceName && !tab.sessionId)}
      layout="work" composerExtras={composerExtras} showSessionSidebar={false} lockPageScroll={false} onActiveSessionIdChange={sessionChanged}
      modeStorageScope={`work:${tab.key}`} reviewTag={reviewTag} onReviewTagConsumed={tagConsumed} />
  </div>;
}

export function WorkView({
  coreApi, projects, terminalEnabled, visible = true, desktop = false, desktopChatListHost, desktopNewChatHost,
  onOpenWork, onOpenSearch, channelState = {}, workers = [], bulletins = [], onWorkersChanged, onOpenProjects,
  onOpenTerminalSettings, onOpenChannelSession, onOpenAgents, onOpenProject, toolbarActions, incomingDraft, onDraftApplied,
  onOpenCanvas, desktopHandle, pageContextHost, pageProjectId
}: {
  coreApi: CoreApi;
  projects: RecordValue[];
  terminalEnabled: boolean;
  visible?: boolean;
  desktop?: boolean;
  desktopChatListHost?: HTMLElement | null;
  desktopNewChatHost?: HTMLElement | null;
  onOpenWork?: () => void;
  onOpenSearch?: () => void;
  onOpenAgents?: () => void;
  onOpenProject?: (projectId: string) => void;
  onOpenCanvas?: (workspaceId: string) => void;
  desktopHandle?: React.Ref<DesktopWorkHandle>;
  pageContextHost?: HTMLElement | null;
  pageProjectId?: string | null;
  toolbarActions?: React.ReactNode;
  incomingDraft?: string;
  onDraftApplied?: () => void;
  channelState?: any;
  workers?: any[];
  bulletins?: any[];
  onWorkersChanged?: () => void;
  onOpenProjects: () => void;
  onOpenTerminalSettings: () => void;
  onOpenChannelSession?: (id: string) => void;
}) {
  const [state, setState] = useState(readWorkState);
  const [sessions, setSessions] = useState<RecordValue[]>([]);
  const [agents, setAgents] = useState<RecordValue[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState("");
  const [actionError, setActionError] = useState("");
  const [contextHost, setContextHost] = useState<HTMLDivElement | null>(null);
  const [creating, setCreating] = useState(false);
  const creatingRef = useRef(false);
  const [chatsVisible, setChatsVisible] = useState(() => window.innerWidth > 1000);
  const [terminalStarted, setTerminalStarted] = useState(state.terminalOpen);
  const [terminalHeight, setTerminalHeight] = useState(260);
  const [panelWidth, setPanelWidth] = useState(460);
  const [panelExpanded, setPanelExpanded] = useState(false);
  const [toolTabs, setToolTabs] = useState<WorkPanel[]>([]);
  const [sideAgent, setSideAgent] = useState("");
  const [sideSessions, setSideSessions] = useState<Record<string, string>>({});
  const [sideGeneration, setSideGeneration] = useState(0);
  const [reviewTags, setReviewTags] = useState<Record<string, ReviewTag>>({});
  const [boardRoute, setBoardRoute] = useState({ projectId: "", tab: "tasks", task: null as string | null });
  const shellRef = useRef<HTMLElement | null>(null);
  const aliveRef = useRef(true);
  const refreshEpochRef = useRef(0);
  const navigationEpoch = useRef(0);
  const project = projects.find((item) => item.id === state.projectId);
  const activeTab = state.tabs.find((tab) => tab.key === state.activeKey);
  const inspector = visible ? contextHost : (!pageProjectId || pageProjectId === state.projectId) ? pageContextHost : null;
  useEffect(() => {
    if (desktop && state.showDesktopTabs && visible) {
      shellRef.current?.querySelector(".work-chat-tabs .work-tab.active")?.scrollIntoView({ block: "nearest", inline: "nearest" });
    }
  }, [desktop, state.activeKey, state.showDesktopTabs, visible]);
  const selectedAgentId = agents.some((agent) => agent.id === state.agentId) ? state.agentId : String(agents[0]?.id || "");
  const sideAgentId = agents.some(agent => agent.id === sideAgent) ? sideAgent : selectedAgentId;
  const sideKey = JSON.stringify([state.projectId, sideAgentId]);
  const sideSession = sideSessions[sideKey];
  const panel = state.panel;
  const panelTabs = desktop && panel ? (toolTabs.includes(panel) ? toolTabs : [...toolTabs, panel]) : panel ? [panel] : [];
  useEffect(() => {
    if (desktop && panel) setToolTabs(tabs => tabs.includes(panel) ? tabs : [...tabs, panel]);
    if (desktop && panel) shellRef.current?.querySelector(".desktop-tool-tabs [aria-selected=true]")?.scrollIntoView({ block: "nearest", inline: "nearest" });
  }, [desktop, panel]);
  function closePanel() {
    const remaining = panelTabs.filter(item => item !== panel);
    setPanelExpanded(false);
    setToolTabs(remaining);
    setState(previous => ({ ...previous, panel: remaining[remaining.length - 1] || null }));
  }
  // Keep the new editor mounted when the first message gives it a real session.
  const draftTab = useMemo<WorkChat | null>(() =>
    desktop && !activeTab && selectedAgentId
      ? { key: crypto.randomUUID(), sessionId: "", agentId: selectedAgentId, projectId: state.projectId, title: "New chat" }
      : null, [desktop, activeTab, selectedAgentId, state.projectId]);
  const panes = draftTab ? [...state.tabs, draftTab] : state.tabs;
  useEffect(() => {
    if (incomingDraft) setState((previous) => ({ ...previous, activeKey: null }));
  }, [incomingDraft]);
  const currentBoardRoute = boardRoute.projectId === state.projectId ? boardRoute : { tab: "tasks", task: null };

  useEffect(() => { writeWorkState(state); }, [state]);
  useEffect(() => {
    aliveRef.current = true;
    return () => { aliveRef.current = false; };
  }, []);

  const refresh = useCallback(async () => {
    const epoch = ++refreshEpochRef.current;
    try {
      const [sessionList, agentList] = await Promise.all([
        coreApi.fetchAllAgentSessions({ limit: 500 }), coreApi.fetchAgents()
      ]);
      if (!aliveRef.current || epoch !== refreshEpochRef.current) return;
      if (!Array.isArray(sessionList) || !Array.isArray(agentList)) throw new Error("Could not load chats and agents. Check the Core connection.");
      setSessions(sessionList);
      setAgents(agentList);
      setLoadError("");
      setState((previous) => {
        let changed = false;
        const tabs = previous.tabs.map((tab) => {
          const session = sessionList.find((item) => item.id === tab.sessionId && item.agentId === tab.agentId);
          if (!session?.title || session.title === tab.title) return tab;
          changed = true;
          return { ...tab, title: String(session.title) };
        });
        return changed ? { ...previous, tabs } : previous;
      });
    } catch (error) {
      if (aliveRef.current && epoch === refreshEpochRef.current) setLoadError(error instanceof Error ? error.message : "Could not load chats.");
    } finally {
      if (aliveRef.current && epoch === refreshEpochRef.current) setLoading(false);
    }
  }, [coreApi]);

  useEffect(() => {
    if (!visible && !desktop) return;
    void refresh();
    const timer = window.setInterval(() => { if (!document.hidden) void refresh(); }, 8000);
    window.addEventListener("focus", refresh);
    return () => { window.clearInterval(timer); window.removeEventListener("focus", refresh); };
  }, [refresh, visible, desktop]);

  const reviewTagConsumed = useCallback((key: string, id: string) => {
    setReviewTags((previous) => {
      if (previous[key]?.id !== id) return previous;
      const next = { ...previous };
      delete next[key];
      return next;
    });
  }, []);

  const sessionChanged = useCallback((tab: WorkChat, sessionId: string) => {
    setState((previous) => {
      const duplicate = previous.tabs.find((item) => item.agentId === tab.agentId && item.sessionId === sessionId && item.key !== tab.key);
      if (duplicate) return { ...closeWorkChat(previous, tab.key), activeKey: duplicate.key, projectId: duplicate.projectId };
      if (!tab.sessionId && !previous.tabs.some((item) => item.key === tab.key)) {
        return { ...previous, activeKey: tab.key, projectId: tab.projectId, tabs: [...previous.tabs, { ...tab, sessionId }] };
      }
      return { ...previous, tabs: previous.tabs.map((item) => item.key === tab.key ? { ...item, sessionId, title: "New chat" } : item) };
    });
    void refresh();
  }, [refresh]);

  function selectProject(id: string) {
    setState((previous) => ({ ...previous, projectId: id || null,
      activeKey: previous.tabs.find((tab) => tab.projectId === (id || null))?.key || null }));
    setActionError("");
    onOpenWork?.();
  }

  function openChat(session: RecordValue) {
    navigationEpoch.current++;
    const key = `${session.agentId}:${session.id}`;
    const tab: WorkChat = { key, sessionId: String(session.id), agentId: String(session.agentId),
      projectId: session.projectId || null, title: String(session.title || "Chat") };
    setState((previous) => {
      // A tab keeps its key when /clear creates a successor session.
      const existing = previous.tabs.find((item) => item.agentId === tab.agentId && item.sessionId === tab.sessionId);
      return { ...previous, activeKey: existing?.key || key, projectId: tab.projectId,
        tabs: existing ? previous.tabs : [...previous.tabs, tab] };
    });
    setActionError("");
    onOpenWork?.();
  }

  function startDesktopChat() {
    navigationEpoch.current++;
    setState((previous) => ({ ...previous, activeKey: null }));
    setActionError("");
    onOpenWork?.();
  }

  function startProjectChat(projectId: string | null) {
    navigationEpoch.current++;
    setState((previous) => ({ ...previous, projectId, activeKey: null }));
    setActionError("");
    onOpenWork?.();
  }

  async function openAgentChat(agentId: string) {
    if (creatingRef.current) return;
    const epoch = ++navigationEpoch.current;
    creatingRef.current = true;
    onOpenWork?.();
    try {
      const session = await coreApi.openLongChat(agentId, "user");
      if (!session?.id) throw new Error("Could not open this agent’s chat.");
      if (aliveRef.current && navigationEpoch.current === epoch) {
        setState((current) => ({ ...current, agentId }));
        openChat({ ...session, agentId });
        void refresh();
      }
    } catch (error) {
      if (aliveRef.current && navigationEpoch.current === epoch) setActionError(error instanceof Error ? error.message : "Could not open chat.");
    } finally { creatingRef.current = false; }
  }

  useImperativeHandle(desktopHandle, () => ({
    refresh: () => void refresh(),
    newProjectChat: startProjectChat,
    openTool(panel, id) {
      if (id && id !== state.projectId) selectProject(id);
      setPanelExpanded(false);
      if (panel === "terminal") setTerminalStarted(true);
      setState((previous) => panel === "terminal" ? { ...previous, terminalOpen: true } : { ...previous, panel });
      onOpenWork?.();
    },
    openSession(agentId, sessionId) {
      const session = sessions.find((item) => item.agentId === agentId && item.id === sessionId);
      if (session) {
        openChat(session);
        return;
      }
      const epoch = ++navigationEpoch.current;
      onOpenWork?.();
      void coreApi.fetchAgentSession(agentId, sessionId).then((detail) => {
        if (!aliveRef.current || navigationEpoch.current !== epoch) return;
        if (!detail?.summary) {
          setActionError("This conversation is unavailable.");
          return;
        }
        openChat({ ...(detail.summary as RecordValue), agentId, id: sessionId });
      }).catch(() => {
        if (aliveRef.current && navigationEpoch.current === epoch) setActionError("Could not load this conversation.");
      });
    }
  }));

  async function createChat(projectId: string | null = state.projectId): Promise<WorkChat | null> {
    if (creatingRef.current || !selectedAgentId) return null;
    creatingRef.current = true;
    setCreating(true);
    setActionError("");
    try {
      const session = await coreApi.createAgentSession(selectedAgentId, { separateChat: true, ...(projectId ? { projectId } : {}) });
      if (!session?.id) throw new Error("Could not create chat. Try again.");
      if (!aliveRef.current) return null;
      const record = { ...session, agentId: selectedAgentId, projectId };
      const tab: WorkChat = { key: `${selectedAgentId}:${session.id}`, agentId: selectedAgentId,
        projectId, sessionId: String(session.id), title: String(session.title || "New chat") };
      setSessions((previous) => [record, ...previous]);
      setState((previous) => ({ ...previous, tabs: [...previous.tabs, tab], activeKey: tab.key, projectId }));
      onOpenWork?.();
      return tab;
    } catch (error) {
      if (aliveRef.current) setActionError(error instanceof Error ? error.message : "Could not create chat.");
      return null;
    } finally {
      creatingRef.current = false;
      if (aliveRef.current) setCreating(false);
    }
  }

  async function addReviewTag(payload: SourceControlComposeTagPayload) {
    const target = activeTab || await createChat();
    if (!target) {
      setActionError("Choose an agent and open a chat to add a review note.");
      return;
    }
    setReviewTags((previous) => ({ ...previous, [target.key]: { ...payload, id: crypto.randomUUID() } }));
  }

  function togglePanel(panel: WorkPanel) {
    setPanelExpanded(false);
    setState((previous) => ({ ...previous, panel: previous.panel === panel ? null : panel }));
  }

  function toggleTerminal() {
    setTerminalStarted(true);
    setState((previous) => ({ ...previous, terminalOpen: !previous.terminalOpen }));
  }

  useEffect(() => {
    if (!visible) return;
    function onKeyDown(event: KeyboardEvent) {
      if ((event.ctrlKey || event.metaKey) && !event.altKey && !event.shiftKey && event.key.toLowerCase() === "j") {
        event.preventDefault();
        setTerminalStarted(true);
        setState((previous) => ({ ...previous, terminalOpen: !previous.terminalOpen }));
      }
    }
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [visible]);

  function startResize(event: React.PointerEvent<HTMLDivElement>, target: "panel" | "terminal") {
    event.preventDefault();
    event.currentTarget.setPointerCapture(event.pointerId);
    const origin = { x: event.clientX, y: event.clientY, panel: panelWidth, terminal: terminalHeight };
    const handle = event.currentTarget;
    const move = (next: PointerEvent) => {
      if (target === "panel") setPanelWidth(Math.max(320, Math.min((shellRef.current?.clientWidth || 1000) * 0.65, origin.panel + origin.x - next.clientX)));
      else setTerminalHeight(Math.max(140, Math.min((shellRef.current?.clientHeight || 800) * 0.65, origin.terminal + origin.y - next.clientY)));
    };
    const stop = () => { handle.removeEventListener("pointermove", move); handle.removeEventListener("pointerup", stop); handle.removeEventListener("pointercancel", stop); };
    handle.addEventListener("pointermove", move);
    handle.addEventListener("pointerup", stop);
    handle.addEventListener("pointercancel", stop);
  }

  const agentOptions = <WorkPicker label="Agent for new chats" value={selectedAgentId || ""}
    options={agents.map((agent) => ({ id: String(agent.id), label: String(agent.displayName || agent.id) }))}
    onChange={(agentId) => setState((previous) => ({ ...previous, agentId }))} />;
  const projectName = String(project?.name || state.projectId || "Personal");
  const projectPicker = desktop && draftTab ? <WorkPicker label="Choose chat context" value={state.projectId || ""}
    options={[{ id: "", label: "Personal" }, ...projects.map((item) => ({ id: String(item.id), label: String(item.name || item.id) }))]}
    onChange={(id) => setState((previous) => ({ ...previous, projectId: id || null }))} /> : null;
  const chatList = <>
    <div className="work-list-heading"><h2>Projects</h2><span>{projects.length}</span><button type="button" className="work-icon-button" onClick={() => void refresh()} aria-label="Refresh Work chats"><Icon name="refresh" /></button></div>
    {loadError ? <div className="work-error" role="alert">{loadError}<button type="button" onClick={() => void refresh()}>Retry</button></div> : null}
    <WorkProjectChats projects={projects} sessions={sessions} activeChat={activeTab} selectedProjectId={state.projectId}
      loading={loading} creating={creating || !selectedAgentId} onSelectProject={selectProject} onOpenChat={openChat}
      onCreateChat={(projectId) => void createChat(projectId)} />
    {!projects.length ? <button type="button" className="work-projects-link" onClick={onOpenProjects}><Icon name="create_new_folder" />Open projects</button> : null}
  </>;

  return <main ref={shellRef} className={`work-shell ${desktop ? "desktop-work-shell" : ""} ${chatsVisible ? "" : "work-chats-hidden"} ${state.panel ? "work-has-panel" : ""} ${panelExpanded ? "work-panel-expanded" : ""}`}
    data-testid="work-view" style={{ "--work-panel-width": `${panelWidth}px`, "--work-terminal-height": `${terminalHeight}px` } as React.CSSProperties}>
    {desktop ? <header className="work-header desktop-work-header">
      <h1 className="desktop-visually-hidden">Work</h1>
      <DesktopModePicker />
      <button className="desktop-work-search" type="button" onClick={onOpenSearch}>
        <Icon name="search" />Search all messages and projects
      </button>
      <div className="desktop-toolbar-actions">
        {toolbarActions}
        <button className="work-icon-button" type="button" aria-label="Toggle tools" title="Toggle tools"
          aria-pressed={Boolean(state.panel)} onClick={() => togglePanel(state.panel || "files")}><Icon name="right_panel_open" /></button>
      </div>
    </header> : <header className="work-header">
      <button type="button" className="work-icon-button" aria-label={chatsVisible ? "Hide chats" : "Show chats"} aria-pressed={chatsVisible} onClick={() => setChatsVisible((value) => !value)}><Icon name="left_panel_open" /></button>
      <h1>Work</h1><span className="work-header-divider">/</span><span className="work-header-project">{project?.name || (state.projectId ? state.projectId : "All projects")}</span>
      <button type="button" className="work-header-new" disabled={creating || !selectedAgentId} onClick={() => void createChat()}><Icon name="add" />{creating ? "Creating…" : "New chat"}</button>
    </header>}
    {desktop && desktopNewChatHost && createPortal(
      <button type="button" className="sidebar-item desktop-sidebar-new-chat" aria-label="New chat"
        onClick={startDesktopChat}><Icon name="edit_square" /><span className="sidebar-label">New chat</span></button>,
      desktopNewChatHost
    )}
    {desktop ? desktopChatListHost && onOpenAgents && onOpenProject && createPortal(
      <DesktopRecents projects={projects} agents={agents} sessions={sessions} active={visible ? activeTab : undefined}
        showTabs={state.showDesktopTabs} onToggleTabs={() => setState((previous) => ({ ...previous, showDesktopTabs: !previous.showDesktopTabs }))}
        loading={loading} error={loadError} onRetry={() => void refresh()} onOpenAgent={openAgentChat}
        onOpenChat={openChat} onNewChat={startProjectChat} onManageProjects={onOpenProjects}
        onManageAgents={onOpenAgents} onOpenProject={onOpenProject} />, desktopChatListHost
    ) : <aside className="work-chats" aria-label="Work chats" hidden={!chatsVisible}>{chatList}</aside>}
    <section className="work-center" aria-label="Chat workspace">
      <div className="work-chat-tabs" role="tablist" aria-label="Open chats" hidden={desktop && (!state.showDesktopTabs || !state.tabs.length)} onKeyDown={(event) => {
        if ((event.target as HTMLElement).getAttribute("role") !== "tab" || !["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
        event.preventDefault();
        const current = state.tabs.findIndex((tab) => tab.key === state.activeKey);
        const index = event.key === "Home" ? 0 : event.key === "End" ? state.tabs.length - 1
          : (current + (event.key === "ArrowRight" ? 1 : -1) + state.tabs.length) % state.tabs.length;
        const tab = state.tabs[index];
        if (!tab) return;
        setState((previous) => ({ ...previous, activeKey: tab.key, projectId: tab.projectId }));
        event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="tab"]')[index]?.focus();
      }}>
        {state.tabs.map((tab) => <div key={tab.key} className={`work-tab ${tab.key === state.activeKey ? "active" : ""}`}>
          <button type="button" role="tab" aria-selected={tab.key === state.activeKey} tabIndex={tab.key === state.activeKey ? 0 : -1} aria-controls={`work-chat-${tab.key}`}
            onClick={() => setState((previous) => ({ ...previous, activeKey: tab.key, projectId: tab.projectId }))} title={tab.title}><Icon name="chat_bubble_outline" /><span>{tab.title}</span></button>
          <button type="button" aria-label={`Close chat ${tab.title}`} title="Close tab" onClick={() => setState((previous) => closeWorkChat(previous, tab.key))}><Icon name="close" /></button>
        </div>)}
        <button type="button" className="work-icon-button" aria-label="Open new chat tab" title="New chat" disabled={!selectedAgentId || creating}
          onClick={desktop ? startDesktopChat : () => void createChat()}><Icon name="add" /></button>
      </div>
      {actionError ? <div className="work-error" role="alert">{actionError}<button type="button" aria-label="Dismiss Work error" onClick={() => setActionError("")}><Icon name="close" /></button></div> : null}
      <div className="work-chat-stage">
        {panes.map((tab) => <WorkChatPane key={tab.key} tab={tab} active={tab === draftTab || tab.key === state.activeKey}
          desktopContext={desktop && inspector && onOpenCanvas && (tab === draftTab || tab.key === state.activeKey)
            ? { container: inspector, openCanvas: onOpenCanvas } : undefined}
          agentName={desktop ? agents.find((agent) => agent.id === tab.agentId)?.displayName || tab.agentId : undefined}
          projectPicker={tab === draftTab ? projectPicker : null}
          incomingDraft={tab === draftTab ? incomingDraft : undefined}
          onDraftApplied={onDraftApplied}
          desktopWorkspaceName={desktop ? String(projects.find((item) => item.id === tab.projectId)?.name || "Personal") : undefined}
          reviewTag={reviewTags[tab.key] || null} onSessionChange={sessionChanged} onReviewTagConsumed={reviewTagConsumed} composerExtras={agentOptions} />)}
        {!activeTab && desktop && !draftTab && <DesktopChatGreeting name={projectName} canDraft={false}
          notice={loadError || (loading ? "Loading agents…" : "Create an agent in Agents to start chatting.")} />}
        {!activeTab && !desktop ? <div className="work-empty-state"><div className="work-empty"><Icon name="chat_bubble_outline" /><h2>Room to work.</h2><p>Open a chat, bring in your files,<br />and keep everything in one place.</p>
          {!loading && !agents.length && !loadError ? <p>Create an agent in Agents to start chatting.</p> : null}
          <div className="work-empty-tools">{PANELS.map((panel) => <button type="button" key={panel.id} onClick={() => togglePanel(panel.id)}><Icon name={panel.icon} />{panel.title}</button>)}</div>
        </div><div className="work-start-composer">{agentOptions}<button type="button" disabled={!selectedAgentId || creating} onClick={() => void createChat()}><Icon name="add" />New chat</button></div></div> : null}
      </div>
      <div className="work-terminal-slot" hidden={!state.terminalOpen}>
        <div className="work-resizer work-resizer-horizontal" role="separator" aria-label="Terminal height" aria-orientation="horizontal" tabIndex={0}
          onPointerDown={(event) => startResize(event, "terminal")} onKeyDown={(event) => {
            if (["ArrowUp", "ArrowDown"].includes(event.key)) { event.preventDefault(); setTerminalHeight((value) => Math.max(140, Math.min(500, value + (event.key === "ArrowUp" ? 20 : -20)))); }
          }} />
        {terminalStarted && terminalEnabled ? <WorkTerminal coreApi={coreApi} projectId={state.projectId} repoPath={project?.repoPath || null}
          visible={visible && state.terminalOpen} height={terminalHeight} onClose={() => setState((previous) => ({ ...previous, terminalOpen: false }))} /> : null}
        {!terminalEnabled ? <div className="work-terminal-unavailable"><Icon name="terminal" /><p>Enable the dashboard terminal to run commands here.</p><button type="button" onClick={onOpenTerminalSettings}>Terminal settings</button></div> : null}
      </div>
    </section>
    {state.panel && visible ? <aside className={`work-context work-context-${state.panel}`} aria-label={`${DESKTOP_PANELS.find((panel) => panel.id === state.panel)?.title} panel`}>
      <div className="work-resizer work-resizer-vertical" role="separator" aria-label="Panel width" aria-orientation="vertical" tabIndex={0}
        onPointerDown={(event) => startResize(event, "panel")} onKeyDown={(event) => {
          if (["ArrowLeft", "ArrowRight"].includes(event.key)) { event.preventDefault(); setPanelWidth((value) => Math.max(320, Math.min(800, value + (event.key === "ArrowLeft" ? 20 : -20)))); }
        }} />
      <header className="work-panel-head">
        {desktop ? <div role="tablist" aria-label="Open tools" className="desktop-tool-tabs">
          {panelTabs.map(id => {
            const tool = DESKTOP_PANELS.find(item => item.id === id);
            return tool && <button key={id} type="button" role="tab" aria-selected={state.panel === id} title={tool.title}
              onClick={() => setState(previous => ({ ...previous, panel: id }))}><Icon name={tool.icon} /><span>{tool.title}</span></button>;
          })}
        </div> : <><Icon name={PANELS.find((panel) => panel.id === state.panel)?.icon || "folder"} /><h2>{PANELS.find((panel) => panel.id === state.panel)?.title}</h2></>}
        <button type="button" className="work-icon-button" aria-label={panelExpanded ? "Restore Work panel" : "Expand Work panel"} title={panelExpanded ? "Restore panel" : "Expand panel"} onClick={() => setPanelExpanded((value) => !value)}><Icon name={panelExpanded ? "close_fullscreen" : "open_in_full"} /></button>
        <button type="button" className="work-icon-button" aria-label="Close Work panel" onClick={closePanel}><Icon name="close" /></button></header>
      {panelTabs.map(id => <div key={id} className="work-panel-content" hidden={state.panel !== id} role={desktop ? "tabpanel" : undefined}>
        {!project && id !== "devices" && id !== "side-chat" ? <div className="work-panel-empty"><Icon name="folder_open" /><p>Choose a project to open {id === "kanban" ? "its board" : id === "review" ? "its changes" : "its files"}.</p><button type="button" onClick={desktop ? onOpenProjects : () => setChatsVisible(true)}>Show projects</button></div> : null}
        {project && id === "files" ? <ProjectFilesTab key={project.id} project={project} /> : null}
        {project && id === "review" ? <ProjectSourceControlDiffPanel key={project.id} projectId={project.id} open
          onClose={closePanel} onAddSourceControlComposeTag={(payload) => void addReviewTag(payload)} /> : null}
        {id === "devices" && state.panel === id && <DesktopDevices />}
        {id === "side-chat" && <div className="desktop-side-chat" aria-label="Side chat">
          <header><WorkPicker label="Side chat agent" value={sideAgentId}
            options={agents.map(item => ({ id: item.id, label: item.displayName || item.id }))} onChange={setSideAgent} />
            <button type="button" className="work-icon-button" aria-label="New side chat" disabled={!sideSession} onClick={() => {
              setSideSessions(previous => ({ ...previous, [sideKey]: "" }));
              setSideGeneration(previous => previous + 1);
            }}><Icon name="add" /></button>
          </header>
          {sideAgentId ? <AgentChatTab key={sideKey + sideGeneration} agentId={sideAgentId}
            initialSessionId={sideSession || null} startBlank={!sideSession} layout="work" showSessionSidebar={false}
            lockPageScroll={false} desktopSideChat projectId={state.projectId}
            desktopAgentName={agents.find(item => item.id === sideAgentId)?.displayName || sideAgentId}
            desktopWorkspaceName={projectName} modeStorageScope={"side:" + sideKey}
            onActiveSessionIdChange={(session) => {
              if (!session || session === sideSession) return;
              setSideSessions(previous => ({ ...previous, [sideKey]: session }));
              void refresh();
            }} /> : <p className="work-muted">Create an agent to start a side chat.</p>}
        </div>}
        {project && id === "kanban" ? <ProjectsView key={project.id} embedded desktop={desktop} channelState={channelState} workers={workers} bulletins={bulletins}
          routeProjectId={project.id} routeProjectTab={currentBoardRoute.tab} routeProjectTaskReference={currentBoardRoute.task}
          onRouteProjectChange={(_id, tab, task) => setBoardRoute({ projectId: project.id, tab: tab === "review" ? "review" : "tasks", task: task || null })}
          onWorkersChanged={onWorkersChanged} onNavigateToChannelSession={onOpenChannelSession} /> : null}
      </div>)}
    </aside> : null}
    {desktop ? <DesktopWorkInspector server={resolveApiBase()} project={projectName} contextHost={setContextHost}
      repository={project?.repoPath || undefined}
      projectId={state.projectId} openReview={() => { setPanelExpanded(false); setState(previous => ({ ...previous, panel: "review" })); }}
      openTerminal={() => { setTerminalStarted(true); setState(previous => ({ ...previous, terminalOpen: true })); }}
      tools={<DesktopToolItems open={(panel) => panel === "terminal" ? toggleTerminal() : togglePanel(panel)} />} /> : <nav className="work-tool-rail" aria-label="Work panels">
      {PANELS.map((panel) => <button type="button" key={panel.id} className={`work-icon-button ${state.panel === panel.id ? "active" : ""}`}
        aria-label={panel.title} title={panel.title} aria-pressed={state.panel === panel.id} onClick={() => togglePanel(panel.id)}><Icon name={panel.icon} /></button>)}
      <span className="work-tool-rail-separator" />
      <button type="button" className={`work-icon-button ${state.terminalOpen ? "active" : ""}`} aria-label="Terminal" aria-pressed={state.terminalOpen} title="Terminal (Ctrl/⌘ J)" onClick={toggleTerminal}><Icon name="terminal" /></button>
    </nav>}
  </main>;
}
