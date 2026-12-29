import React, { useEffect, useState } from "react";
import { fetchLongChat, updateLongChatTask, cancelLongChatTasks } from "../../../api";
import { AgentPetIcon } from "./AgentPetSprite";
import { WorkerTaskCard } from "./WorkerTaskCard";
import "./longChat.css";

type DelegatedWorker = { sessionId: string; title: string };

export function LongChatPanel({ agentId, sessionId, onOpenWorker, inspector = false, delegated = [] }: {
  agentId: string;
  sessionId: string | null;
  onOpenWorker: (sessionId: string, title?: string) => void;
  inspector?: boolean;
  delegated?: DelegatedWorker[];
}) {
  const [conversation, setConversation] = useState<any>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState("");
  const [expanded, setExpanded] = useState(false);

  useEffect(() => {
    setConversation(null);
    setError("");
    if (!sessionId) return;
    let disposed = false;
    let timer: ReturnType<typeof setTimeout>;
    async function refresh() {
      try {
        const next = await fetchLongChat(agentId, sessionId);
        if (!disposed) { setConversation(next); setError(""); }
      } catch (failure) { if (!disposed) setError(String(failure)); }
      if (!disposed) timer = setTimeout(refresh, 2000);
    }
    void refresh();
    return () => { disposed = true; clearTimeout(timer); };
  }, [agentId, sessionId]);

  const tasks = conversation?.assignments?.flatMap((assignment) => assignment.tasks.map((task) => ({ ...task, assignmentTitle: assignment.title }))) || [];
  const activeStatuses = ["queued", "running", "waiting_input"];
  const active = tasks.filter((task) => activeStatuses.includes(task.attempts.at(-1)?.status));
  const taskSessions = new Set(tasks.flatMap((task) => task.attempts.map((attempt) => attempt.sessionId)));
  const extraWorkers = delegated.filter((worker) => !taskSessions.has(worker.sessionId));
  const workerCount = tasks.length + extraWorkers.length;
  async function act(taskId, action) {
    if (!sessionId) return;
    setBusy(taskId || "all");
    try {
      if (taskId) setConversation(await updateLongChatTask(agentId, sessionId, taskId, action));
      else { await cancelLongChatTasks(agentId, sessionId); setConversation(await fetchLongChat(agentId, sessionId)); }
      setError("");
    } catch (failure) { setError(String(failure)); }
    finally { setBusy(""); }
  }

  const counts = [
    ["running", "working"], ["waiting_input", "waiting for input"], ["queued", "queued"],
    ["completed", "completed"], ["failed", "failed"], ["cancelled", "cancelled"]
  ].map(([status, label]) => ({ label, count: tasks.filter((task) => task.attempts.at(-1)?.status === status).length }))
    .filter((item) => item.count > 0);

  if (!workerCount && !error) return null;
  return <section className={`long-chat-panel${inspector ? " desktop-inspector-workers" : ""}`} data-testid="long-chat-panel" aria-label="Worker activity">
    <div className="long-chat-summary">
      <button type="button" className="long-chat-summary-toggle" aria-expanded={expanded} onClick={() => setExpanded(!expanded)}>
        {!inspector && <span className="chat-worker-avatar-stack" aria-hidden="true">
          {tasks.slice(0, 4).map((task) => <AgentPetIcon key={task.id} agentId={agentId} />)}
        </span>}
        <span className="long-chat-summary-copy"><strong>Workers · {workerCount}</strong>
          {counts.length > 0 && (!inspector || active.length > 0 || !extraWorkers.length) && <span>{inspector
            ? active.length ? `${active.length} active` : "No active workers"
            : counts.map((item) => `${item.count} ${item.label}`).join(" · ")}</span>}
        </span>
        <span className="material-symbols-rounded" aria-hidden="true">{expanded ? "expand_less" : "expand_more"}</span>
      </button>
      {active.length > 0 && (!inspector || expanded) && <button type="button" disabled={Boolean(busy)} onClick={() => void act(null, "cancel")}>Stop all tasks</button>}
    </div>
    {error && <p role="alert">{error}</p>}
    {expanded && <div className="long-chat-workers">
      {tasks.map((task) => {
        const attempt = task.attempts.at(-1);
        return <WorkerTaskCard key={task.id} agentId={agentId} title={task.title} status={attempt?.status}
          summary={inspector ? "" : attempt?.summary} sessionId={attempt?.sessionId} attemptNumber={attempt?.number} onOpen={onOpenWorker}>
          {activeStatuses.includes(attempt?.status) && <button type="button" disabled={Boolean(busy)} onClick={() => void act(task.id, "cancel")}>Cancel</button>}
          {["failed", "cancelled"].includes(attempt?.status) && <button type="button" disabled={Boolean(busy)} onClick={() => void act(task.id, "retry")}>Retry</button>}
          {task.attempts.length > 1 && <details><summary>Previous attempts</summary>{task.attempts.slice(0, -1).map((previous) => <button type="button" key={previous.id} disabled={!previous.sessionId} onClick={() => onOpenWorker(previous.sessionId, task.title)}>Attempt {previous.number}: {previous.status}</button>)}</details>}
        </WorkerTaskCard>;
      })}
      {extraWorkers.map((worker) => <WorkerTaskCard key={worker.sessionId} agentId={agentId} title={worker.title}
        sessionId={worker.sessionId} status={null} onOpen={onOpenWorker} />)}
    </div>}
  </section>;
}
