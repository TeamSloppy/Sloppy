import React, { useState } from "react";
import { fetchAgents } from "../../api";
import { fetchProactiveInbox, updateProactiveFinding, type ProactiveFinding } from "../../shared/api/proactivity";
import { navigateToTaskScreen } from "../../app/routing/navigateToTaskScreen";
import { DesktopEmpty, DesktopFilter, DesktopSection } from "./DesktopSection";
import { useDesktopData } from "./desktopData";

async function loadAttention() {
  const agents = await fetchAgents();
  if (!agents) throw new Error("Could not load agents.");
  const inboxes = await Promise.allSettled(agents.map((agent) => fetchProactiveInbox(String(agent.id))));
  const findings: ProactiveFinding[] = [];
  const issues: string[] = [];
  inboxes.forEach((result, index) => {
    const name = agents[index].displayName || agents[index].id;
    if (result.status === "rejected") {
      issues.push(`Could not load updates from ${name}.`);
      return;
    }
    const inbox = result.value;
    findings.push(...inbox.findings);
    for (const message of Object.values(inbox.sourceErrors || {})) issues.push(`${name} · ${message}`);
    if (inbox.lastAnalysisError) issues.push(`${name} · ${inbox.lastAnalysisError}`);
  });
  findings.sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt));
  return { findings, issues };
}

export function DesktopAttention({ onChat }: { onChat: (agentId: string, sessionId: string) => void }) {
  const { data, error, busy, refresh } = useDesktopData(loadAttention, 30000);
  const [filter, setFilter] = useState("Active");
  const [changing, setChanging] = useState(false);
  const [message, setMessage] = useState("");
  const visible = data?.findings.filter((item) => filter === "All history" ||
    (!item.dismissedAt && !item.resolvedAt && (!item.snoozedUntil || Date.parse(item.snoozedUntil) <= Date.now()))) ?? [];

  async function act(item: ProactiveFinding, action: "read" | "dismiss" | "snooze") {
    setChanging(true);
    setMessage("");
    try {
      await updateProactiveFinding(item.agentId, item.id, action);
      await refresh();
    } catch (reason) {
      setMessage(reason instanceof Error ? reason.message : "Could not update this finding.");
    } finally { setChanging(false); }
  }
  return <DesktopSection title="Attention" error={error} busy={busy} refresh={refresh} actions={
    <DesktopFilter label="Finding history" options={["Active", "All history"]} value={filter} onChange={setFilter} />
  }>
    {message && <p role="alert">{message}</p>}
    {data?.issues.map((issue, index) => <p role="alert" key={index}>{issue}</p>)}
    {busy && !data && <p role="status">Loading attention…</p>}
    {data && !data.issues.length && !error && !visible.length &&
      <DesktopEmpty icon="task_alt" title="You’re all caught up">Updates from your agents will appear here when a task or pull request needs your next step.</DesktopEmpty>}
    {visible.map((finding) => <article key={finding.agentId + ":" + finding.id} className="desktop-section-item">
      <small>{finding.agentId} · {new Date(finding.createdAt).toLocaleString()}</small>
      <h2>{finding.source.title}</h2>
      <p>{finding.reason}</p>
      <p>{finding.evidence}</p>
      <strong>{finding.nextStep}</strong>
      <div className="desktop-section-actions">
        <button type="button" onClick={() => onChat(finding.agentId, finding.sessionId)}>Discuss with agent</button>
        {finding.source.taskId && <button type="button" onClick={() => navigateToTaskScreen(finding.source.taskId!)}>Open task</button>}
        {finding.source.url && /^https?:\/\//i.test(finding.source.url) &&
          <a target="_blank" rel="noopener noreferrer" href={finding.source.url}>Open source ↗</a>}
        {!finding.readAt && <button type="button" disabled={changing} onClick={() => void act(finding, "read")}>Mark read</button>}
        {!finding.resolvedAt && !finding.dismissedAt && <>
          <button type="button" disabled={changing} onClick={() => void act(finding, "snooze")}>Snooze 24h</button>
          <button type="button" disabled={changing} onClick={() => void act(finding, "dismiss")}>Dismiss</button>
        </>}
      </div>
    </article>)}
  </DesktopSection>;
}
