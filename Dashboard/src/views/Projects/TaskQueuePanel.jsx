import React, { useEffect, useRef, useState } from "react";
import { requestTaskQueue } from "../../shared/api/coreApi";

const phaseLabels = {
  queued: "Queued", planning: "Planning", waiting: "Waiting", running: "Running",
  completed: "Completed", blocked: "Blocked"
};
const reasonLabels = {
  pickup_paused: "Pickup paused", project_policy: "Project policy", worker_capacity: "Worker busy",
  dependencies: "Dependencies", invalid_graph: "Invalid task graph", executor: "Executor unavailable",
  clarification: "Clarification", review: "Review", reviewer: "Reviewer unavailable", retry: "Retry scheduled",
  review_failed: "Review failed", reconciliation_required: "Needs manual verification",
  planning_failed: "Planning failed", execution_failed: "Execution failed"
};

export function TaskQueuePanel({ project, task, dirty }) {
  const [run, setRun] = useState(undefined);
  const [error, setError] = useState("");
  const [refresh, setRefresh] = useState(0);
  const [pending, setPending] = useState(false);
  const mutation = useRef(null);
  const projectId = project.id;
  const taskId = task.id;
  const eligible = !project.isArchived && !task.isArchived && !task.swarmId && !task.stageAssignments
    && !task.teamId && !task.executionNodeId && task.createdBy !== "autopilot"
    && (task.status === "backlog" || task.status === "ready");
  const canExecute = eligible && task.kind !== "planning";
  const canDecompose = eligible && !task.parentTaskId && task.status === "backlog";
  const active = Boolean(run && run.phase !== "completed" && run.phase !== "blocked");

  useEffect(() => () => mutation.current?.abort(), []);

  useEffect(() => {
    if (pending) return;
    const controller = new AbortController();
    let timer;
    async function read() {
      try {
        const next = await requestTaskQueue(projectId, taskId, { signal: controller.signal });
        if (controller.signal.aborted) return;
        setRun(next);
        if (next && next.phase !== "completed" && next.phase !== "blocked") {
          timer = setTimeout(read, 2000);
        }
      } catch (failure) {
        if (!controller.signal.aborted) setError(failure.message);
      }
    }
    void read();
    return () => { controller.abort(); clearTimeout(timer); };
  }, [projectId, taskId, pending, refresh]);

  async function enqueue(intent) {
    if (mutation.current || dirty || run !== null) return;
    const controller = new AbortController();
    mutation.current = controller;
    setError("");
    setPending(true);
    try {
      const next = await requestTaskQueue(projectId, taskId, { intent, signal: controller.signal });
      if (!controller.signal.aborted) setRun(next);
    } catch (failure) {
      if (!controller.signal.aborted) setError(failure.message);
    } finally {
      mutation.current = null;
      if (!controller.signal.aborted) setPending(false);
    }
  }

  if (!run && !canExecute && !canDecompose) return null;
  return (
    <section className="td-queue" aria-label="Kanban queue">
      <h3>Kanban queue</h3>
      {run ? (
        <p role="status" className="td-queue-status">
          <strong>{run.intent === "decompose" ? "Decompose" : "Execute"} · {phaseLabels[run.phase] || run.phase}</strong>
          {run.reason ? ` — ${reasonLabels[run.reason] || run.reason}` : ""}
          {run.message ? <span>{run.message}</span> : null}
        </p>
      ) : run === undefined && !error ? <p role="status">Checking queue…</p> : null}
      {error ? <p role="alert" className="td-queue-error">{error}</p> : null}
      {!run || active && error ? (
        <div className="td-queue-actions">
          {!run && canExecute && <button type="button" disabled={pending || dirty || run !== null} onClick={() => enqueue("execute")}>Execute</button>}
          {!run && canDecompose && <button type="button" disabled={pending || dirty || run !== null} onClick={() => enqueue("decompose")}>Decompose</button>}
          {error && <button type="button" onClick={() => { setError(""); setRefresh((value) => value + 1); }}>Refresh status</button>}
        </div>
      ) : null}
      {!run && dirty && <p>Save task changes before queueing.</p>}
      {!run && pending && <p role="status">Submitting…</p>}
    </section>
  );
}
