import React, { useEffect, useMemo, useRef, useState } from "react";
import { AgentPetIcon } from "../agents/components/AgentPetSprite";
import { useNotifications } from "../notifications/NotificationContext";
import { DesktopWorkIcon as Icon } from "../work/DesktopWorkChrome";
import { requestJson, resolveApiBase } from "../../shared/api/httpClient";
import type { WorkChat } from "../work/workState";
import { ProjectIcon } from "../../components/ProjectIcon";
import { DesktopChatActivity } from "./DesktopChatActivity";

type RecordValue = Record<string, any>;
type Layout = "all" | "projects" | "archived";
type Preferences = { pinned: string[]; archived: string[]; layout: Layout; cards: boolean;
  projectColors: Record<string, string>; chatColors: Record<string, string> };

const colors = [
  ["Default", ""], ["Red", "#ff6961"], ["Orange", "#ffab5e"], ["Yellow", "#fbd463"],
  ["Green", "#71d687"], ["Blue", "#78acff"], ["Pink", "#ff8ab2"]
];

function colorStyle(value: string) {
  const color = colors.find(([, hex]) => hex === value)?.[1];
  return color ? { "--sidebar-row-tint": color } as React.CSSProperties : undefined;
}

function ColorChoices({ label, value, onChange }: { label: string; value: string; onChange: (value: string) => void }) {
  return <fieldset className="desktop-sidebar-colors"><legend>{label}</legend>
    {colors.map(([name, hex]) => <button key={name} type="button" title={name} aria-label={name}
      aria-pressed={(value || "") === hex} style={colorStyle(hex)} onClick={() => onChange(hex)} />)}
  </fieldset>;
}

const preferenceKey = "sloppy.desktop.recents.v1";

function readPreferences(): Preferences {
  try {
    const saved = JSON.parse(localStorage.getItem(preferenceKey) || "{}");
    return {
      pinned: Array.isArray(saved.pinned) ? saved.pinned : [],
      archived: Array.isArray(saved.archived) ? saved.archived : [],
      layout: ["all", "archived"].includes(saved.layout) ? saved.layout : "projects",
      cards: saved.cards === true,
      projectColors: saved.projectColors || {}, chatColors: saved.chatColors || {}
    };
  } catch {
    return { pinned: [], archived: [], layout: "projects", cards: false, projectColors: {}, chatColors: {} };
  }
}

function dayLabel(date: Date) {
  if (!Number.isFinite(date.getTime())) return "Earlier";
  const today = new Date();
  const yesterday = new Date();
  yesterday.setDate(today.getDate() - 1);
  if (date.toDateString() === today.toDateString()) return "Today";
  if (date.toDateString() === yesterday.toDateString()) return "Yesterday";
  return date.toLocaleDateString(undefined, { month: "short", day: "numeric", year: date.getFullYear() === today.getFullYear() ? undefined : "numeric" });
}

function toggle(items: string[], id: string) {
  return items.includes(id) ? items.filter((item) => item !== id) : [...items, id];
}

function chatKey(chat: RecordValue) {
  return JSON.stringify([chat.agentId, chat.id]);
}

function chatTree(chats: RecordValue[], pinned: string[]) {
  const byKey = new Map(chats.map((chat) => [chatKey(chat), chat]));
  const byID = new Map<string, RecordValue | null>();
  for (const chat of chats) byID.set(chat.id, byID.has(chat.id) ? null : chat);
  const parentOf = (chat: RecordValue) => chat.parentSessionId
    ? byKey.get(chatKey({ agentId: chat.agentId, id: chat.parentSessionId })) || byID.get(chat.parentSessionId) : null;
  const parents = new Map<string, string>();
  const children = new Map<string, RecordValue[]>();
  const roots: RecordValue[] = [];
  for (const chat of byKey.values()) {
    const key = chatKey(chat);
    const parent = pinned.includes(key) ? null : parentOf(chat);
    const visited = new Set([key]);
    let cursor = parent;
    while (cursor && !visited.has(chatKey(cursor))) {
      visited.add(chatKey(cursor));
      cursor = parentOf(cursor);
    }
    if (parent && !cursor) {
      const parentKey = chatKey(parent);
      parents.set(key, parentKey);
      children.set(parentKey, [...(children.get(parentKey) || []), chat]);
    } else roots.push(chat);
  }
  return { roots, children, parents };
}

export function DesktopRecents({ agents, projects, sessions, active, loading, error, onRetry, onOpenAgent,
  onOpenProject, onOpenChat, onNewChat, onManageAgents, onManageProjects, showTabs, onToggleTabs }: {
  showTabs?: boolean;
  onToggleTabs: () => void;
  agents: RecordValue[];
  projects: RecordValue[];
  sessions: RecordValue[];
  active?: WorkChat;
  loading: boolean;
  error: string;
  onRetry: () => void;
  onOpenAgent: (id: string) => void;
  onOpenProject: (id: string) => void;
  onOpenChat: (session: RecordValue) => void;
  onNewChat: (projectId: string | null) => void;
  onManageAgents: () => void;
  onManageProjects: () => void;
}) {
  const [preferences, setPreferences] = useState(readPreferences);
  const [editing, setEditing] = useState<RecordValue | null>(null);
  const [menu, setMenu] = useState<RecordValue | null>(null);
  const [projectMenu, setProjectMenu] = useState<RecordValue | null>(null);
  const [renameError, setRenameError] = useState("");
  const [saving, setSaving] = useState(false);
  const menuDialog = useRef<HTMLDialogElement>(null);
  const { notifications } = useNotifications();
  const { layout, cards, pinned, archived } = preferences;
  const [collapsedProjects, setCollapsedProjects] = useState<Set<string>>(new Set());
  const [expandedChats, setExpandedChats] = useState<Record<string, boolean>>({});
  const serverName = window.__SLOPPY_CONFIG__?.desktopInstance || new URL(resolveApiBase()).hostname;

  useEffect(() => {
    try { localStorage.setItem(preferenceKey, JSON.stringify(preferences)); } catch { /* Memory-only preferences. */ }
  }, [preferences]);
  useEffect(() => {
    if (menu || projectMenu) menuDialog.current?.showModal();
    else menuDialog.current?.close();
  }, [menu, projectMenu]);

  const chats = useMemo(() => sessions
    .filter((chat) => chat.agentId && chat.id && chat.kind !== "heartbeat")
    .sort((a, b) => Date.parse(b.updatedAt || b.createdAt) - Date.parse(a.updatedAt || a.createdAt)), [sessions]);
  const displayed = useMemo(() => chats.filter((chat) => archived.includes(chatKey(chat)) === (layout === "archived")), [chats, archived, layout]);
  const { roots, children, parents } = useMemo(() => chatTree(displayed, layout === "archived" ? [] : pinned), [displayed, layout, pinned]);
  const priority = roots.filter((chat) => pinned.includes(chatKey(chat)) && layout !== "archived");
  const activeAncestors = new Set<string>();
  let ancestor = active && parents.get(chatKey({ agentId: active.agentId, id: active.sessionId }));
  while (ancestor) { activeAncestors.add(ancestor); ancestor = parents.get(ancestor); }
  const groups = new Map<string, RecordValue[]>();
  if (layout === "projects") for (const project of projects) groups.set(project.id, []);
  for (const chat of roots) {
    if (layout !== "archived" && pinned.includes(chatKey(chat))) continue;
    const key = layout === "projects" ? chat.projectId || "" : dayLabel(new Date(chat.updatedAt || chat.createdAt));
    const group = groups.get(key) || [];
    group.push(chat);
    groups.set(key, group);
  }

  function closeMenu() {
    setMenu(null);
    setProjectMenu(null);
    setEditing(null);
    setRenameError("");
  }

  async function rename(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!editing || saving) return;
    const title = String(new FormData(event.currentTarget).get("title") || "").trim();
    if (!title) return;
    setSaving(true);
    try {
      const result = await requestJson({
        path: `/v1/agents/${encodeURIComponent(editing.agentId)}/sessions/${encodeURIComponent(editing.id)}/title`,
        method: "POST", body: { title }
      });
      if (!result.ok) throw new Error("Could not rename this chat. Try again.");
      closeMenu();
      onRetry();
    } catch (reason) {
      setRenameError(reason instanceof Error ? reason.message : "Could not rename this chat.");
    } finally { setSaving(false); }
  }

  function renderChat(chat: RecordValue) {
    const selected = active?.sessionId === chat.id && active.agentId === chat.agentId;
    const pending = notifications.some((item) => !item.read && item.type === "tool_approval" &&
      item.metadata?.agentId === chat.agentId && item.metadata?.sessionId === chat.id);
    const title = String(chat.title || "Untitled chat");
    const key = chatKey(chat);
    const branches = children.get(key);
    const expanded = expandedChats[key] ?? activeAncestors.has(key);
    return <div key={key} className="desktop-recent-branch">
    <div className={`desktop-recent${selected ? " selected" : ""}`} style={colorStyle(preferences.chatColors[key])}
      onContextMenu={(event) => { event.preventDefault(); setMenu(chat); }}>
      {branches && <button type="button" className="desktop-branch-toggle" aria-expanded={expanded}
        aria-label={`${expanded ? "Collapse" : "Expand"} subchats for ${title}`}
        onClick={() => setExpandedChats((previous) => ({ ...previous, [key]: !expanded }))}>
        <Icon name={expanded ? "expand_more" : "chevron_right"} />
      </button>}
      <button type="button" className="desktop-recent-title" onClick={() => onOpenChat(chat)} title={title}
        aria-current={selected ? "true" : undefined}>
        <span>{title}</span>
        <DesktopChatActivity agentId={chat.agentId} sessionId={chat.id} updatedAt={chat.updatedAt} selected={selected} approval={pending} />
      </button>
      <button type="button" className="desktop-recent-actions" onClick={() => setMenu(chat)}
        aria-label={`Actions for ${title}`}><Icon name="more_horiz" /></button>
    </div>
    {expanded && branches && <div className="desktop-recent-children" aria-label={`Subchats for ${title}`}>{branches.map(renderChat)}</div>}
    </div>;
  }

  return <section className="desktop-recents" aria-label="Work chats">
    <div className="desktop-list-label">
      <button type="button" data-testid="sidebar-nav-agents" onClick={onManageAgents}>Agents</button>
    </div>
    {agents.map((agent) => <button key={agent.id} type="button" className="desktop-agent-row"
      aria-current={active?.agentId === agent.id && chats.some((chat) => chat.id === active.sessionId && chat.kind === "long_chat") ? "true" : undefined}
      onClick={() => onOpenAgent(agent.id)} title={agent.displayName || agent.id}>
      <AgentPetIcon agentId={agent.id} paletteId={agent.pet?.visual?.paletteId} />
      <span>{agent.displayName || agent.id}</span>
    </button>)}
    {!agents.length && !error && <p>{loading ? "Loading agents…" : "No agents yet"}</p>}
    {error && <div role="alert">{error} <button type="button" onClick={onRetry}>Retry</button></div>}
    {!!priority.length && <>
      <h3>Priority</h3>
      <div className={cards ? "desktop-recent-cards" : ""}>{priority.map(renderChat)}</div>
    </>}
    <div className="desktop-list-label">
      <span>{layout === "projects" ? "Projects" : layout === "archived" ? "Archived" : "All chats"}</span>
      <details className="desktop-list-menu actor-team-search-wrap">
        <summary aria-label="Chat list options" className="actor-team-search"><Icon name="more_horiz" /></summary>
        <div className="actor-team-dropdown" onClick={(event) => {
          if ((event.target as HTMLElement).closest("button")) event.currentTarget.closest("details")?.removeAttribute("open");
        }}>
          {(["all", "projects", "archived"] as const).map((value) =>
            <button type="button" key={value} aria-pressed={layout === value}
              onClick={() => setPreferences((current) => ({ ...current, layout: value }))}>
              {value === "all" ? "All chats" : value === "projects" ? "Group by project" : "Archived chats"}
            </button>)}
          <button type="button" onClick={onToggleTabs}>{showTabs ? "Hide chat tabs" : "Show chat tabs"}</button>
          <button type="button" onClick={onManageProjects} data-testid="sidebar-nav-projects">Manage projects</button>
          <button type="button" onClick={onRetry}>Refresh chats</button>
        </div>
      </details>
      <button type="button" aria-label={cards ? "Show as list" : "Show as cards"}
        onClick={() => setPreferences((current) => ({ ...current, cards: !cards }))}>
        <Icon name={cards ? "list" : "grid_view"} />
      </button>
    </div>
    {!groups.size && !loading && !error && <p>{layout === "archived" ? "No archived chats" : "No chats yet"}</p>}
    {[...groups].map(([key, group]) => {
      const project = layout === "projects";
      const expanded = !project || !collapsedProjects.has(key);
      const record = project ? projects.find((item) => item.id === key) : undefined;
      const label = project ? (record?.name || key || "Personal") : key;
      return <section className="desktop-recent-group" key={key}>
        {project ? <div className="desktop-project-row" style={colorStyle(preferences.projectColors[key])}
          onContextMenu={record ? (event) => { event.preventDefault(); setProjectMenu(record); } : undefined}>
          <button aria-expanded={expanded} type="button" aria-label={`${expanded ? "Collapse" : "Expand"} ${label}`}
            onClick={() => setCollapsedProjects((previous) => new Set(toggle([...previous], key)))}>
            <Icon name={expanded ? "expand_more" : "chevron_right"} />
          </button>
          <button className="desktop-recent-project-link" type="button" title={key ? `${label} · ${serverName}` : label}
            aria-label={label} onClick={() => key ? onOpenProject(key) : onNewChat(null)}>
            <ProjectIcon icon={record?.icon} fallback={key ? "folder_open" : "person"}
              className="desktop-recent-project-icon" fallbackClassName="material-symbols-rounded" />
            <span className="desktop-recent-project-title">{label}</span>
            {key && <span className="desktop-project-machine" title={serverName}>{serverName}</span>}
          </button>
          <button type="button" aria-label={`New chat in ${label}`} onClick={() => onNewChat(key || null)}><Icon name="add" /></button>
          {record && <button type="button" className="desktop-project-actions" aria-label={`Actions for project ${label}`} onClick={() => setProjectMenu(record)}><Icon name="more_horiz" /></button>}
        </div> : <h3>{label}</h3>}
        {expanded && <div className={cards ? "desktop-recent-cards" : ""}>{group.map(renderChat)}</div>}
      </section>;
    })}
    <dialog ref={menuDialog} className="desktop-chat-menu" aria-label={editing ? "Rename chat" : projectMenu ? "Project actions" : "Chat actions"}
      onCancel={(event) => { event.preventDefault(); if (!saving) closeMenu(); }}>
      {editing ? <form onSubmit={rename}>
        <label>Chat title<input name="title" defaultValue={editing.title} autoFocus required /></label>
        {renameError && <p role="alert">{renameError}</p>}
        <button type="submit" disabled={saving}>Save</button>
      </form> : projectMenu ? <>
        <strong>{projectMenu.name}</strong>
        <ColorChoices label="Project color" value={preferences.projectColors[projectMenu.id]}
          onChange={(value) => setPreferences((current) => ({ ...current, projectColors: { ...current.projectColors, [projectMenu.id]: value } }))} />
      </> : menu && <>
        <strong>{menu.title || "Untitled chat"}</strong>
        <button type="button" onClick={() => setEditing(menu)}>Rename</button>
        {layout !== "archived" && <button type="button" onClick={() => {
          setPreferences((current) => ({ ...current, pinned: toggle(current.pinned, chatKey(menu)) }));
          closeMenu();
        }}>{pinned.includes(chatKey(menu)) ? "Unpin" : "Pin"}</button>}
        <button type="button" onClick={() => {
          setPreferences((current) => ({ ...current, archived: toggle(current.archived, chatKey(menu)) }));
          closeMenu();
        }}>{archived.includes(chatKey(menu)) ? "Restore chat" : "Archive chat"}</button>
        <ColorChoices label="Chat color" value={preferences.chatColors[chatKey(menu)]}
          onChange={(value) => setPreferences((current) => ({ ...current, chatColors: { ...current.chatColors, [chatKey(menu)]: value } }))} />
      </>}
      <button type="button" onClick={closeMenu} disabled={saving}>Cancel</button>
    </dialog>
  </section>;
}
