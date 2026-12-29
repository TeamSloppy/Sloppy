import React, { useEffect, useRef } from "react";
import { DesktopWorkIcon as Icon } from "../work/DesktopWorkChrome";
import { DesktopConnectionStatus } from "./DesktopConnectionStatus";
import { DesktopMachinePicker } from "./DesktopMachinePicker";
import "./desktopSidebar.css";

interface NavigationItem {
  id: string;
  label: { title: string; icon: string };
}

const primary = ["attention", "sites", "pull-requests", "today", "scheduled", "workspaces", "artifacts"];
const separate = ["config", "agents", "projects"];

export function DesktopSidebar({ items, selected, compact, mobileOpen, onClose, onToggle, onSelect, chatHost, newChatHost, onResize, footer }: {
  items: NavigationItem[];
  selected: string;
  compact: boolean;
  mobileOpen: boolean;
  onClose: () => void;
  onToggle: () => void;
  onSelect: (id: string) => void;
  chatHost: React.Ref<HTMLDivElement>;
  newChatHost: React.Ref<HTMLDivElement>;
  onResize: (width: number) => void;
  footer: React.ReactNode;
}) {
  const sidebar = useRef<HTMLElement>(null);
  const drag = useRef<{ x: number; width: number } | null>(null);

  function resize(width: number) {
    onResize(Math.round(Math.max(220, Math.min(800, window.innerWidth - 640, width))));
  }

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
      <DesktopMachinePicker sidebar />
      <DesktopConnectionStatus />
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
    {!compact && <div className="desktop-sidebar-resize" role="separator" aria-label="Resize sidebar"
      aria-orientation="vertical" tabIndex={0}
      onPointerDown={(event) => {
        if (event.button !== 0 || !sidebar.current) return;
        drag.current = { x: event.clientX, width: sidebar.current.getBoundingClientRect().width };
        event.currentTarget.setPointerCapture(event.pointerId);
      }}
      onPointerMove={(event) => {
        const start = drag.current;
        if (start && event.currentTarget.hasPointerCapture(event.pointerId)) resize(start.width + event.clientX - start.x);
      }}
      onLostPointerCapture={() => { drag.current = null; }}
      onKeyDown={(event) => {
        if (!sidebar.current || !["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
        event.preventDefault();
        const width = sidebar.current.getBoundingClientRect().width;
        resize(event.key === "Home" ? 220 : event.key === "End" ? 800 : width + (event.key === "ArrowLeft" ? -16 : 16));
      }} />}
  </aside>;
}
