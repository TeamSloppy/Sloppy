import React, { useEffect, useRef, useState } from "react";
import { fetchAgentConfig } from "../../api";
import { DesktopWorkIcon as Icon } from "../work/DesktopWorkChrome";

type Agent = { id: string; displayName: string; role?: string };
const icons: Record<string, string> = {
  overview: "account_circle", attention: "notifications_active", chat: "chat_bubble_outline",
  workers: "engineering", memories: "neurology", tasks: "task_alt", skills: "school",
  tools: "handyman", channels: "forum", cron: "schedule", config: "tune"
};

export function DesktopAgentSections({ agent, current, tabs, onSelect, onBack }: {
  agent: Agent;
  current: string;
  tabs: { id: string; title: string }[];
  onSelect: (tab: string) => void;
  onBack: () => void;
}) {
  const links = [...tabs];
  links.splice(4, 0, { id: "memories", title: "Memories" });
  return <nav className="desktop-project-sections desktop-agent-sections" aria-label="Agent sections">
    <h2>{agent.displayName}</h2>
    {links.map(({ id, title }) => <button key={id} type="button" className={`agent-tab ${current === id ? "active" : ""}`}
      data-testid={"agent-tab-" + id} aria-current={current === id ? "page" : undefined} onClick={() => onSelect(id)}>
      <Icon name={icons[id]} />{title}
    </button>)}
    <button className="agent-tab" type="button" onClick={onBack}><Icon name="arrow_back" />All agents</button>
  </nav>;
}

const files = [
  ["agentsMarkdown", "AGENTS.md"], ["identityMarkdown", "IDENTITY.md"],
  ["soulMarkdown", "SOUL.md"], ["userMarkdown", "USER.md"], ["heartbeatMarkdown", "HEARTBEAT.md"]
];

export function DesktopAgentProfile({ agent, onChat }: { agent: Agent; onChat: () => void }) {
  const [documents, setDocuments] = useState<Record<string, string> | null>(null);
  const [active, setActive] = useState(files[0]);
  const [error, setError] = useState(false);
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    let cancelled = false;
    void fetchAgentConfig(agent.id).then(result => {
      if (cancelled) return;
      if (!result) setError(true);
      else setDocuments((result.documents || {}) as Record<string, string>);
    }).catch(() => { if (!cancelled) setError(true); });
    return () => { cancelled = true; };
  }, [agent.id]);

  return <section className="desktop-agent-profile">
    <header>
      <div><h1>{agent.displayName}</h1><p>{agent.role || "General-purpose assistant"}</p></div>
      <button type="button" onClick={onChat}>Open chat</button>
    </header>
    <div className="desktop-agent-files" aria-label="Agent files">
      {files.map(file => <button type="button" disabled={!documents} key={file[0]}
        onClick={() => { setActive(file); dialog.current?.showModal(); }}>{file[1]}</button>)}
      {error && <span role="alert">Agent files unavailable.</span>}
    </div>
    <dialog ref={dialog} aria-label="Agent file" className="desktop-agent-file">
      <header><h2>{active[1]}</h2><button type="button" aria-label="Close file" onClick={() => dialog.current?.close()}><Icon name="close" /></button></header>
      <pre>{documents?.[active[0]] || "This file is empty."}</pre>
    </dialog>
  </section>;
}
