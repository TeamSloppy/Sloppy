import React, { useEffect, useRef } from "react";
import { DesktopWorkIcon as Icon } from "../work/DesktopWorkChrome";
import { resolveApiBase } from "../../shared/api/httpClient";
import "./desktopSidebar.css";

interface NavigationItem {
  id: string;
  label: { title: string; icon: string };
}

const primary = ["attention", "sites", "pull-requests", "today", "scheduled", "workspaces", "artifacts"];
const separate = ["config", "agents", "projects"];

export function DesktopSidebar({ items, selected, compact, mobileOpen, onClose, onToggle, onSelect, chatHost, newChatHost, footer }: {
  items: NavigationItem[];
  selected: string;
  compact: boolean;
  mobileOpen: boolean;
  onClose: () => void;
  onToggle: () => void;
  onSelect: (id: string) => void;
  chatHost: React.Ref<HTMLDivElement>;
  newChatHost: React.Ref<HTMLDivElement>;
  footer: React.ReactNode;
}) {
  const sidebar = useRef<HTMLElement>(null);

  useEffect(() => {
    const dismiss = (event: Event) => {
      for (const menu of sidebar.current?.querySelectorAll<HTMLDetailsElement>("details[open]") || []) {
        if (event.type === "keydown" || !menu.contains(event.target as Node)) {
          menu.open = false;
          if (event.type === "keydown") menu.querySelector("summary")?.focus();
        }
      }
    };
    const escape = (event: KeyboardEvent) => { if (event.key === "Escape") dismiss(event); };
    document.addEventListener("pointerdown", dismiss);
    document.addEventListener("keydown", escape);
    return () => {
      document.removeEventListener("pointerdown", dismiss);
      document.removeEventListener("keydown", escape);
    };
  }, []);

  function go(id: string) {
    onSelect(id);
    onClose();
    for (const menu of sidebar.current?.querySelectorAll("details[open]") || []) menu.removeAttribute("open");
  }

  function link(item: NavigationItem) {
    const title = ({ workspaces: "Workspace", nodes: "Mesh", costs: "Usage" } as Record<string, string>)[item.id] || item.label.title;
    return <button key={item.id} type="button" className="desktop-nav-link"
      aria-current={selected === item.id ? "page" : undefined} aria-label={title} title={title}
      data-testid={`sidebar-nav-${item.id}`} onClick={() => go(item.id)}>
      <Icon name={item.label.icon} /><span>{title}</span>
    </button>;
  }

  return <aside ref={sidebar} className={`sidebar desktop-sidebar ${compact ? "compact" : "full"} ${mobileOpen ? "mobile-open" : ""}`} aria-label="Sloppy">
    <div className="desktop-sidebar-top">
      <button type="button" className="desktop-sidebar-toggle" aria-label={compact ? "Expand sidebar" : "Collapse sidebar"} onClick={onToggle}>
        <Icon name="left_panel_open" />
      </button>
      {mobileOpen && <button type="button" aria-label="Close menu" onClick={onClose}><Icon name="close" /></button>}
    </div>
    {!compact && <strong className="desktop-wordmark">sloppy.</strong>}
    <nav className="desktop-sidebar-scroll" aria-label="Main navigation">
      <div ref={newChatHost} className="desktop-new-chat-host" />
      {primary.map((id) => items.find((item) => item.id === id)).filter((item): item is NavigationItem => !!item).map(link)}
      {!compact && <div ref={chatHost} className="desktop-chat-list-host" />}
    </nav>
    <footer className="desktop-sidebar-footer">
      <details className="desktop-instance-switch">
        <summary aria-label="Instances" title="Instances"><Icon name="layers" /></summary>
        <div className="desktop-footer-menu">
          <strong>{window.__SLOPPY_CONFIG__?.desktopInstance || new URL(resolveApiBase()).host}</strong>
          <button type="button" onClick={() => window.sloppyDesktop?.openConsole()}>Sloppy Console</button>
          <button type="button" onClick={() => window.sloppyDesktop?.chooseServer()}>Change server</button>
        </div>
      </details>
      <button type="button" aria-label="Manage projects" title="Projects" onClick={() => go("projects")}><Icon name="folder_open" /></button>
      <details>
        <summary aria-label="More sections" title="More sections"><Icon name="more_horiz" /></summary>
        <div className="desktop-footer-menu">
          {items.filter((item) => !primary.includes(item.id) && !separate.includes(item.id)).map(link)}
          {compact && items.filter((item) => item.id === "agents").map(link)}
          <div className="desktop-footer-extras" onClick={event => {
            if (!(event.target as Element).closest("a,button")) return;
            event.currentTarget.closest("details")?.removeAttribute("open");
            onClose();
          }}>{footer}</div>
        </div>
      </details>
      <button type="button" aria-label="Open settings" title="Settings" data-testid="sidebar-nav-config" onClick={() => go("config")}>
        <Icon name="settings" />
      </button>
    </footer>
  </aside>;
}
