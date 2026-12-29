import React, { useEffect, useMemo, useRef, useState } from "react";
import {
  fetchInitiativeActivities,
  createProjectInitiative,
  fetchInitiativeArtifacts,
  fetchInitiativeDecisionPackets,
  fetchProject,
  fetchProjectInitiatives,
  updateInitiativeDecisionPacket,
  updateProjectInitiative
} from "../../api";
import { LoadingSkeleton } from "../../components/LoadingSkeleton";
import { buildTaskReference } from "./utils";

const PHASE_LABELS = {
  intake: "Intake",
  framing: "Framing",
  researching: "Researching",
  planning: "Planning",
  executing: "Executing",
  verifying: "Verifying",
  reviewing: "Reviewing",
  needs_user_decision: "Needs User Decision",
  blocked: "Blocked",
  done: "Done",
  abandoned: "Abandoned"
};

const MODE_LABELS = {
  single_agent: "Single Agent",
  delegation: "Delegation",
  swarm: "Swarm",
  council_review: "Council Review"
};

const PHASE_OPTIONS = [
  "intake",
  "framing",
  "researching",
  "planning",
  "executing",
  "verifying",
  "reviewing",
  "needs_user_decision",
  "blocked",
  "done",
  "abandoned"
];

const MODE_OPTIONS = ["single_agent", "delegation", "swarm", "council_review"];

function asString(value, fallback = "") {
  const text = String(value ?? "").trim();
  return text || fallback;
}

function normalizeInitiative(item, index = 0) {
  const id = asString(item?.id, `initiative-${index + 1}`);
  return {
    id,
    title: asString(item?.title, `Initiative ${index + 1}`),
    goal: asString(item?.goal),
    phase: asString(item?.phase, "intake"),
    executionMode: asString(item?.executionMode ?? item?.execution_mode, "single_agent"),
    resumePoint: asString(item?.resumePoint ?? item?.resume_point),
    blocker: asString(item?.blocker),
    successMetrics: Array.isArray(item?.successMetrics) ? item.successMetrics.map((entry) => asString(entry)).filter(Boolean) : [],
    constraints: Array.isArray(item?.constraints) ? item.constraints.map((entry) => asString(entry)).filter(Boolean) : [],
    metadata: item?.metadata && typeof item.metadata === "object" ? item.metadata : {},
    createdAt: asString(item?.createdAt ?? item?.created_at),
    updatedAt: asString(item?.updatedAt ?? item?.updated_at)
  };
}

function normalizeDecisionPacket(item, index = 0) {
  return {
    id: asString(item?.id, `packet-${index + 1}`),
    summary: asString(item?.summary, `Decision ${index + 1}`),
    rationale: asString(item?.rationale),
    requestedAction: asString(item?.requestedAction ?? item?.requested_action),
    resumePoint: asString(item?.resumePoint ?? item?.resume_point),
    status: asString(item?.status, "open"),
    tradeoffs: Array.isArray(item?.tradeoffs) ? item.tradeoffs.map((entry) => asString(entry)).filter(Boolean) : [],
    updatedAt: asString(item?.updatedAt ?? item?.updated_at)
  };
}

function formatDateTime(value) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) {
    return "";
  }
  return new Intl.DateTimeFormat(undefined, {
    dateStyle: "medium",
    timeStyle: "short"
  }).format(date);
}

function previewText(value, limit = 220) {
  const normalized = asString(value).replace(/\s+/g, " ").trim();
  if (!normalized) {
    return "";
  }
  return normalized.length > limit ? `${normalized.slice(0, limit)}...` : normalized;
}

function goalCitations(initiative) {
  if (initiative?.phase !== "done" || !initiative.metadata["sloppy.goalCitations"]) return [];
  try {
    const records = JSON.parse(initiative.metadata["sloppy.goalCitations"]);
    return Array.isArray(records) ? records.filter((item) =>
      Number.isInteger(item?.metric) && typeof item.taskID === "string" && item.taskID && item.resultID) : [];
  } catch {
    return [];
  }
}

function goalSetupMessage(project) {
  if (project?.automaticTaskPickupEnabled === false) return "Enable automatic pickup in project settings to start new tasks.";
  if (!project?.autopilotSettings?.enabled) return "Enable Autopilot in project settings to plan new steps.";
  if (!project.autopilotSettings.defaultAgentId) return "Choose a default agent under Project Settings → Workers.";
  return "";
}

function InitiativeEditor({ initiative, project, busy, desktop, onCancel, onSave }) {
  const dialog = useRef(null);
  useEffect(() => {
    if (desktop && dialog.current && !dialog.current.open) dialog.current.showModal();
  }, [desktop]);
  const [enabled, setEnabled] = useState(initiative?.metadata["sloppy.goalMode"] === "enabled");
  const setupMessage = goalSetupMessage(project);
  const [error, setError] = useState("");

  async function submit(event) {
    event.preventDefault();
    const fields = new FormData(event.currentTarget);
    const text = (name) => String(fields.get(name) || "").trim();
    const lines = (name) => text(name).split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
    const successMetrics = lines("metrics");
    if (!text("title") || !text("goal") || (enabled && !successMetrics.length)) {
      setError("Enter a title, goal and at least one success metric for autonomous work.");
      return;
    }
    const metadata = { ...initiative?.metadata };
    if (enabled || metadata["sloppy.goalMode"]) {
      metadata["sloppy.goalMode"] = enabled ? "enabled" : "paused";
      metadata["sloppy.goalStepLimit"] = text("limit") || metadata["sloppy.goalStepLimit"] || "3";
    }
    setError("");
    const saveError = await onSave({ title: text("title"), goal: text("goal"), successMetrics, constraints: lines("constraints"), metadata });
    if (saveError) setError(saveError);
  }

  const form = (
    <form className="project-goal-form" onSubmit={submit}>
      <h4>{initiative ? "Edit initiative" : "New initiative"}</h4>
      <label>Title<input name="title" autoFocus required maxLength={240} defaultValue={initiative?.title} /></label>
      <label>Goal<textarea name="goal" rows={3} required defaultValue={initiative?.goal} /></label>
      <label>Success metrics, one per line
        <textarea name="metrics" rows={3} required={enabled} defaultValue={initiative?.successMetrics.join("\n")} />
      </label>
      <label>Constraints, one per line
        <textarea name="constraints" rows={2} defaultValue={initiative?.constraints.join("\n")} />
      </label>
      <div className="project-goal-switch">
        <span>Run autonomously</span>
        <label className="agent-tools-switch">
          <input type="checkbox" aria-label="Run autonomously" checked={enabled} onChange={(event) => setEnabled(event.target.checked)} />
          <span className="agent-tools-switch-track" />
        </label>
      </div>
      {enabled && (
        <>
          <label>Maximum steps
            <input name="limit" type="number" min={1} max={10} required
              defaultValue={initiative?.metadata["sloppy.goalStepLimit"] || 3} />
          </label>
          <p className="placeholder-text">
            Each step can create subtasks. After each step, the agent checks the reports against your metrics.
            Project permissions and review rules still apply.
          </p>
          {setupMessage && <p className="placeholder-text">{setupMessage}</p>}
        </>
      )}
      {error && <p role="alert">{error}</p>}
      <div className="project-worker-modal-actions">
        <button className="secondary-action" type="button" disabled={busy} onClick={onCancel}>Cancel</button>
        <button className="settings-primary-action" type="submit" disabled={busy}>
          {busy ? "Saving…" : initiative ? "Save changes" : "Create initiative"}
        </button>
      </div>
    </form>
  );
  if (!desktop) return form;
  return (
    <dialog
      className="desktop-project-dialog"
      ref={dialog}
      aria-label={initiative ? "Edit initiative" : "New initiative"}
      onCancel={(event) => {
        event.preventDefault();
        if (!busy) onCancel();
      }}
    >
      {form}
    </dialog>
  );
}

function ProjectInitiativeCard({
  initiative,
  isSelected,
  onSelect,
  onAdvancePhase,
  onAdvanceMode,
  isSaving
}) {
  return (
    <article className={`project-pane ${isSelected ? "project-pane--active" : ""}`}>
      <div className="project-pane-head">
        <div>
          <h4>{initiative.title}</h4>
          <p className="placeholder-text">{previewText(initiative.goal, 140) || "No goal provided."}</p>
        </div>
        <button type="button" className="project-pane-link" onClick={() => onSelect(initiative.id)}>
          {isSelected ? "Selected" : "Open"}
        </button>
      </div>

      <div className="project-overview-task-meta">
        <span>{PHASE_LABELS[initiative.phase] || initiative.phase}</span>
        <span>{MODE_LABELS[initiative.executionMode] || initiative.executionMode}</span>
        {initiative.updatedAt ? <span>{formatDateTime(initiative.updatedAt)}</span> : null}
      </div>

      {initiative.resumePoint && !initiative.metadata["sloppy.goalMode"] ? (
        <p className="placeholder-text"><strong>Resume:</strong> {initiative.resumePoint}</p>
      ) : null}
      {initiative.blocker ? (
        <p className="placeholder-text"><strong>Blocker:</strong> {initiative.blocker}</p>
      ) : null}

      {!initiative.metadata["sloppy.goalMode"] && <div className="project-worker-modal-actions">
        <button
          type="button"
          className="secondary-action"
          disabled={isSaving}
          onClick={() => onAdvancePhase(initiative)}
        >
          Advance Phase
        </button>
        <button
          type="button"
          className="secondary-action"
          disabled={isSaving}
          onClick={() => onAdvanceMode(initiative)}
        >
          Advance Mode
        </button>
      </div>}
    </article>
  );
}

export function ProjectInitiativesTab({ project, onProjectSnapshot }) {
  const desktop = Boolean(globalThis.window?.__SLOPPY_CONFIG__?.desktopConnectionManaged);
  const projectId = asString(project?.id);
  const [initiatives, setInitiatives] = useState([]);
  const [selectedInitiativeId, setSelectedInitiativeId] = useState("");
  const [decisionPackets, setDecisionPackets] = useState([]);
  const [artifacts, setArtifacts] = useState([]);
  const [activities, setActivities] = useState([]);
  const [statusText, setStatusText] = useState("Loading initiatives...");
  const [isLoading, setIsLoading] = useState(false);
  const [editing, setEditing] = useState(null);
  const [answers, setAnswers] = useState({});
  const [savingInitiativeId, setSavingInitiativeId] = useState("");
  const [resolvingPacketId, setResolvingPacketId] = useState("");

  useEffect(() => {
    if (!projectId) {
      return undefined;
    }
    let cancelled = false;

    async function load() {
      setIsLoading(true);
      setStatusText("Loading initiatives...");
      setEditing(null);
      setAnswers({});
      try {
        const items = await fetchProjectInitiatives(projectId);
        if (cancelled) return;
        const normalized = items.map(normalizeInitiative);
        setInitiatives(normalized);
        setSelectedInitiativeId((current) => {
          if (current && normalized.some((initiative) => initiative.id === current)) {
            return current;
          }
          return normalized[0]?.id || "";
        });
        setStatusText(normalized.length > 0 ? `Loaded ${normalized.length} initiatives` : "No initiatives yet.");
      } catch (error) {
        if (!cancelled) {
          setStatusText(`Failed to load initiatives: ${error instanceof Error ? error.message : "Unknown error"}`);
          setInitiatives([]);
          setSelectedInitiativeId("");
        }
      } finally {
        if (!cancelled) {
          setIsLoading(false);
        }
      }
    }

    load();
    return () => {
      cancelled = true;
    };
  }, [projectId]);

  const selectedInitiative = useMemo(
    () => initiatives.find((initiative) => initiative.id === selectedInitiativeId) || initiatives[0] || null,
    [initiatives, selectedInitiativeId]
  );
  const citations = useMemo(() => goalCitations(selectedInitiative), [selectedInitiative]);
  const blockedTaskId = asString(selectedInitiative?.metadata?.["sloppy.goalBlockedTaskID"]);
  const blockedTask = blockedTaskId ? buildTaskReference(projectId, blockedTaskId) : "";

  const packetCounts = useMemo(() => {
    let open = 0;
    let resolved = 0;
    for (const packet of decisionPackets) {
      if (packet.status === "resolved") {
        resolved += 1;
      } else {
        open += 1;
      }
    }
    return { open, resolved };
  }, [decisionPackets]);

  const linkedTasks = useMemo(() => {
    if (!selectedInitiative?.id) {
      return [];
    }
    const tasks = Array.isArray(project?.tasks) ? project.tasks : [];
    return tasks.filter((task) => String(task?.initiativeID || task?.initiativeId || "").trim() === selectedInitiative.id);
  }, [project?.tasks, selectedInitiative?.id]);

  const linkedTaskCounts = useMemo(() => {
    const counts = {
      total: linkedTasks.length,
      done: 0,
      blocked: 0,
      cancelled: 0,
      active: 0
    };
    for (const task of linkedTasks) {
      const status = asString(task?.status).toLowerCase();
      if (status === "done") {
        counts.done += 1;
      } else if (status === "blocked") {
        counts.blocked += 1;
      } else if (status === "cancelled") {
        counts.cancelled += 1;
      } else {
        counts.active += 1;
      }
    }
    return counts;
  }, [linkedTasks]);

  useEffect(() => {
    if (!projectId || !selectedInitiative?.id) {
      setDecisionPackets([]);
      setArtifacts([]);
      setActivities([]);
      return undefined;
    }
    let cancelled = false;

    async function loadRelated() {
      try {
        const [packetItems, artifactItems, activityItems] = await Promise.all([
          fetchInitiativeDecisionPackets(projectId, selectedInitiative.id),
          fetchInitiativeArtifacts(projectId, selectedInitiative.id),
          fetchInitiativeActivities(projectId, selectedInitiative.id)
        ]);
        if (!cancelled) {
          setDecisionPackets(packetItems.map(normalizeDecisionPacket));
          setArtifacts(
            artifactItems.map((item, index) => ({
              id: asString(item?.path, `artifact-${index + 1}`),
              path: asString(item?.path, `artifact-${index + 1}`)
            }))
          );
          setActivities(
            activityItems.map((item, index) => ({
              id: asString(item?.id, `activity-${index + 1}`),
              kind: asString(item?.kind, "activity"),
              title: asString(item?.title, `Activity ${index + 1}`),
              message: asString(item?.message),
              createdAt: asString(item?.createdAt ?? item?.created_at)
            }))
          );
        }
      } catch {
        if (!cancelled) {
          setDecisionPackets([]);
          setArtifacts([]);
          setActivities([]);
        }
      }
    }

    loadRelated();
    // A missed Kanban event can leave the task list behind the goal. Reconcile
    // on goal changes, without reloading the project on every poll.
    if (selectedInitiative.metadata["sloppy.goalMode"] && onProjectSnapshot) {
      fetchProject(projectId).then((snapshot) => {
        if (!cancelled && snapshot) onProjectSnapshot(snapshot);
      }).catch(() => {
        if (!cancelled) setStatusText("Could not refresh linked tasks.");
      });
    }
    return () => {
      cancelled = true;
    };
  }, [projectId, selectedInitiative?.id, selectedInitiative?.updatedAt, selectedInitiative?.phase,
    selectedInitiative?.metadata["sloppy.goalStepsUsed"]]);

  const hasActiveGoals = initiatives.some((item) => item.metadata["sloppy.goalMode"] === "enabled"
    && !["done", "abandoned"].includes(item.phase));
  useEffect(() => {
    if (!projectId || !hasActiveGoals || editing || savingInitiativeId || resolvingPacketId) return;
    let cancelled = false;
    let timer;
    async function refresh() {
      try {
        if (!document.hidden) {
          const items = await fetchProjectInitiatives(projectId);
          if (!cancelled) setInitiatives(items.map(normalizeInitiative));
        }
      } catch {
        // Keep the last snapshot on a temporary connection failure.
      } finally {
        if (!cancelled) timer = window.setTimeout(refresh, 10000);
      }
    }
    timer = window.setTimeout(refresh, 5000);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [projectId, hasActiveGoals, editing, savingInitiativeId, resolvingPacketId]);

  async function saveGoal(initiative, fields) {
    if (!projectId || savingInitiativeId) return;
    setSavingInitiativeId(initiative?.id || "create");
    try {
      const updated = initiative
        ? await updateProjectInitiative(projectId, initiative.id, fields)
        : await createProjectInitiative(projectId, fields);
      if (!updated) {
        setStatusText("Could not save this initiative.");
        return "Could not save this initiative.";
      }
      const normalized = normalizeInitiative(updated);
      setInitiatives((items) => initiative
        ? items.map((item) => item.id === normalized.id ? normalized : item)
        : [...items, normalized]);
      setSelectedInitiativeId(normalized.id);
      setEditing(null);
      setStatusText(`Saved ${normalized.title}`);
    } catch (error) {
      const message = error instanceof Error ? error.message : "Could not save this initiative.";
      setStatusText(message);
      return message;
    } finally {
      setSavingInitiativeId("");
    }
  }

  async function handleAdvancePhase(initiative) {
    if (!projectId || !initiative?.id) {
      return;
    }
    const currentIndex = PHASE_OPTIONS.indexOf(initiative.phase);
    const nextPhase = PHASE_OPTIONS[Math.min(currentIndex + 1, PHASE_OPTIONS.length - 1)] || initiative.phase;
    if (nextPhase === initiative.phase) {
      return;
    }
    setSavingInitiativeId(initiative.id);
    try {
      const updated = await updateProjectInitiative(projectId, initiative.id, { phase: nextPhase });
      if (!updated) {
        setStatusText(`Failed to update ${initiative.title}.`);
        return;
      }
      const normalized = normalizeInitiative(updated);
      setInitiatives((current) => current.map((item) => (item.id === normalized.id ? normalized : item)));
      setStatusText(`Moved ${initiative.title} to ${PHASE_LABELS[nextPhase] || nextPhase}`);
    } finally {
      setSavingInitiativeId("");
    }
  }

  async function handleAdvanceMode(initiative) {
    if (!projectId || !initiative?.id) {
      return;
    }
    const currentIndex = MODE_OPTIONS.indexOf(initiative.executionMode);
    const nextMode = MODE_OPTIONS[Math.min(currentIndex + 1, MODE_OPTIONS.length - 1)] || initiative.executionMode;
    if (nextMode === initiative.executionMode) {
      return;
    }
    setSavingInitiativeId(initiative.id);
    try {
      const updated = await updateProjectInitiative(projectId, initiative.id, { executionMode: nextMode });
      if (!updated) {
        setStatusText(`Failed to update ${initiative.title}.`);
        return;
      }
      const normalized = normalizeInitiative(updated);
      setInitiatives((current) => current.map((item) => (item.id === normalized.id ? normalized : item)));
      setStatusText(`Moved ${initiative.title} to ${MODE_LABELS[nextMode] || nextMode}`);
    } finally {
      setSavingInitiativeId("");
    }
  }

  async function handleResolvePacket(packet) {
    if (!projectId || !selectedInitiative?.id || !packet?.id || resolvingPacketId) {
      return;
    }
    setResolvingPacketId(packet.id);
    try {
      const resolved = await updateInitiativeDecisionPacket(projectId, selectedInitiative.id, packet.id, {
        status: "resolved",
        resumePoint: answers[packet.id]?.trim() || packet.resumePoint || `Resume ${selectedInitiative.title}`
      });
      if (!resolved) {
        setStatusText(`Failed to resolve ${packet.summary}.`);
        return;
      }
      setDecisionPackets((current) =>
        current.map((item) => (item.id === packet.id ? normalizeDecisionPacket(resolved) : item))
      );
      const refreshedInitiatives = await fetchProjectInitiatives(projectId);
      const normalized = refreshedInitiatives.map(normalizeInitiative);
      setInitiatives(normalized);
      const refreshedActivities = await fetchInitiativeActivities(projectId, selectedInitiative.id);
      setActivities(
        refreshedActivities.map((item, index) => ({
          id: asString(item?.id, `activity-${index + 1}`),
          kind: asString(item?.kind, "activity"),
          title: asString(item?.title, `Activity ${index + 1}`),
          message: asString(item?.message),
          createdAt: asString(item?.createdAt ?? item?.created_at)
        }))
      );
      setStatusText(`Resolved ${packet.summary}`);
    } finally {
      setResolvingPacketId("");
    }
  }

  return (
    <section className="project-tab-layout">
      <section className="project-pane">
        <div className="project-pane-head">
          <div>
            <h4>Initiatives</h4>
            <p className="placeholder-text">Define a goal and decide how the agent should check its progress.</p>
          </div>
          <button type="button" className="project-pane-link" onClick={() => setEditing("create")} disabled={Boolean(editing || savingInitiativeId)}>
            New Initiative
          </button>
        </div>
        {(!desktop || initiatives.length > 0) && <p className="placeholder-text" role="status">{statusText}</p>}
        {editing && (
          <InitiativeEditor
            key={editing}
            desktop={desktop}
            initiative={editing === "create" ? null : initiatives.find((item) => item.id === editing)}
            project={project}
            busy={Boolean(savingInitiativeId)}
            onCancel={() => setEditing(null)}
            onSave={(fields) => saveGoal(initiatives.find((item) => item.id === editing), fields)}
          />
        )}
      </section>


      {isLoading ? (
        <LoadingSkeleton label="Loading initiatives…" variant="cards" cards={3} />
      ) : initiatives.length === 0 ? editing ? null : (
        <section className="project-pane">
          <p className="placeholder-text">No initiatives yet. Create one to start tracking long-lived autonomous work.</p>
        </section>
      ) : (
        <div className="project-analytics-grid">
          <div>
            {initiatives.map((initiative) => (
              <ProjectInitiativeCard
                key={initiative.id}
                initiative={initiative}
                isSelected={initiative.id === selectedInitiative?.id}
                onSelect={setSelectedInitiativeId}
                onAdvancePhase={handleAdvancePhase}
                onAdvanceMode={handleAdvanceMode}
                isSaving={savingInitiativeId === initiative.id}
              />
            ))}
          </div>

          <section className="project-pane">
            <div className="project-pane-head">
              <h4>{selectedInitiative?.title || "Initiative details"}</h4>
              <button type="button" className="project-pane-link" disabled={Boolean(editing || savingInitiativeId)}
                onClick={() => setEditing(selectedInitiative.id)}>Edit goal</button>
            </div>
            {selectedInitiative ? (
              <>
                <p>{selectedInitiative.goal || "No goal provided."}</p>
                {selectedInitiative.metadata["sloppy.goalMode"] && (
                  <div className="project-goal-state">
                    <div className="project-goal-switch">
                      <strong>{selectedInitiative.phase === "done" && citations.length
                        ? "Goal verified"
                        : selectedInitiative.metadata["sloppy.goalMode"] === "paused" ? "Autonomy paused" : "Autonomous goal"}</strong>
                      <span>{selectedInitiative.metadata["sloppy.goalStepsUsed"] || 0} / {selectedInitiative.metadata["sloppy.goalStepLimit"] || 3} steps</span>
                    </div>
                    {selectedInitiative.blocker && <p className="placeholder-text">{selectedInitiative.blocker}</p>}
                    {blockedTask && selectedInitiative.phase === "blocked" && (
                      <a className="project-goal-evidence" href={"/tasks/" + encodeURIComponent(blockedTask)}>
                        Inspect task {blockedTaskId}
                      </a>
                    )}
                    {selectedInitiative.phase === "done" && selectedInitiative.resumePoint && <p>{selectedInitiative.resumePoint}</p>}
                    {selectedInitiative.metadata["sloppy.goalMode"] === "enabled"
                      && !["done", "abandoned"].includes(selectedInitiative.phase)
                      && goalSetupMessage(project) && <p className="placeholder-text">{goalSetupMessage(project)}</p>}
                    {!["done", "abandoned"].includes(selectedInitiative.phase) && (
                      <button type="button" className="secondary-action" disabled={Boolean(editing || savingInitiativeId)}
                        onClick={() => saveGoal(selectedInitiative, { metadata: {
                          ...selectedInitiative.metadata,
                          "sloppy.goalMode": selectedInitiative.metadata["sloppy.goalMode"] === "enabled" ? "paused" : "enabled"
                        } })}>
                        {selectedInitiative.metadata["sloppy.goalMode"] === "enabled" ? "Pause new work" : "Resume new work"}
                      </button>
                    )}
                  </div>
                )}

                <div className="project-overview-task-meta">
                  <span>{PHASE_LABELS[selectedInitiative.phase] || selectedInitiative.phase}</span>
                  <span>{MODE_LABELS[selectedInitiative.executionMode] || selectedInitiative.executionMode}</span>
                  {selectedInitiative.updatedAt ? <span>{formatDateTime(selectedInitiative.updatedAt)}</span> : null}
                </div>

                <div className="project-overview-card-list">
                  <article className="project-overview-card">
                    <strong>Success metrics</strong>
                    {selectedInitiative.successMetrics.length === 0 ? (
                      <p className="placeholder-text">No success metrics defined.</p>
                    ) : (
                      <ul className="project-overview-list">
                        {selectedInitiative.successMetrics.map((metric, index) => (
                          <li key={index}>
                            {metric}
                            {citations.filter((item) => item.metric === index).map(({ taskID, resultID }) => {
                              const reference = buildTaskReference(projectId, taskID);
                              return (
                                <a className="project-goal-evidence" key={resultID}
                                  href={"/tasks/" + encodeURIComponent(reference)} title={resultID}>
                                  View evidence in {taskID}
                                </a>
                              );
                            })}
                          </li>
                        ))}
                      </ul>
                    )}
                  </article>
                  <article className="project-overview-card">
                    <strong>Constraints</strong>
                    {selectedInitiative.constraints.length === 0 ? (
                      <p className="placeholder-text">No constraints defined.</p>
                    ) : (
                      <ul className="project-overview-list">
                        {selectedInitiative.constraints.map((constraint, index) => <li key={index}>{constraint}</li>)}
                      </ul>
                    )}
                  </article>
                  <article className="project-overview-card">
                    <strong>Decision packets</strong>
                    <p className="placeholder-text">Open: {packetCounts.open}</p>
                    <p className="placeholder-text">Resolved: {packetCounts.resolved}</p>
                  </article>
                  <article className="project-overview-card">
                    <strong>Linked tasks</strong>
                    <p className="placeholder-text">Total: {linkedTaskCounts.total}</p>
                    <p className="placeholder-text">Done: {linkedTaskCounts.done}</p>
                    <p className="placeholder-text">Blocked: {linkedTaskCounts.blocked}</p>
                    {linkedTaskCounts.cancelled > 0 && <p className="placeholder-text">Cancelled: {linkedTaskCounts.cancelled}</p>}
                    <p className="placeholder-text">Active: {linkedTaskCounts.active}</p>
                  </article>
                  <article className="project-overview-card">
                    <strong>Artifacts</strong>
                    <p className="placeholder-text">{artifacts.length} linked artifact file{artifacts.length === 1 ? "" : "s"}</p>
                  </article>
                </div>

                <article className="project-pane">
                  <div className="project-pane-head">
                    <h4>Activity</h4>
                  </div>
                  {activities.length === 0 ? (
                    <p className="placeholder-text">No initiative activity yet.</p>
                  ) : (
                    <div className="project-overview-task-list">
                      {activities
                        .slice()
                        .reverse()
                        .map((activity) => (
                          <article key={activity.id} className="project-overview-task">
                            <div className="project-overview-task-head">
                              <strong>{activity.title}</strong>
                              <span className="project-overview-task-status">{activity.kind}</span>
                            </div>
                            {activity.message ? <p className="placeholder-text">{activity.message}</p> : null}
                            {activity.createdAt ? (
                              <div className="project-overview-task-meta">
                                <span>{formatDateTime(activity.createdAt)}</span>
                              </div>
                            ) : null}
                          </article>
                        ))}
                    </div>
                  )}
                </article>

                <article className="project-pane">
                  <div className="project-pane-head">
                    <h4>Decision packets</h4>
                  </div>
                  {decisionPackets.length === 0 ? (
                    <p className="placeholder-text">No decision packets for this initiative yet.</p>
                  ) : (
                    <div className="project-overview-task-list">
                      {decisionPackets.map((packet) => (
                        <article key={packet.id} className="project-overview-task">
                          <div className="project-overview-task-head">
                            <strong>{packet.summary}</strong>
                            <span className="project-overview-task-status">{packet.status}</span>
                          </div>
                          <p className="placeholder-text">{previewText(packet.rationale, 180) || "No rationale provided."}</p>
                          {packet.requestedAction ? (
                            <div className="project-overview-task-meta">
                              <span>{packet.requestedAction}</span>
                              {packet.resumePoint ? <span>Resume: {packet.resumePoint}</span> : null}
                            </div>
                          ) : null}
                          {packet.status !== "resolved" ? (
                            <div className="project-worker-modal-actions">
                              <input aria-label="Decision for the agent" placeholder="Decision for the agent"
                                value={answers[packet.id] || ""}
                                onChange={(event) => setAnswers({ ...answers, [packet.id]: event.target.value })} />
                              <button
                                type="button"
                                className="secondary-action"
                                disabled={Boolean(resolvingPacketId)
                                  || Boolean(selectedInitiative.metadata["sloppy.goalMode"] && !answers[packet.id]?.trim())}
                                onClick={() => handleResolvePacket(packet)}
                              >
                                {resolvingPacketId === packet.id ? "Resolving..." : "Resolve"}
                              </button>
                            </div>
                          ) : null}
                        </article>
                      ))}
                    </div>
                  )}
                </article>

                <article className="project-pane">
                  <div className="project-pane-head">
                    <h4>Linked Tasks</h4>
                  </div>
                  {linkedTasks.length === 0 ? (
                    <p className="placeholder-text">No linked tasks for this initiative yet.</p>
                  ) : (
                    <div className="project-overview-task-list">
                      {linkedTasks.map((task) => (
                        <article key={asString(task?.id)} className="project-overview-task">
                          <div className="project-overview-task-head">
                            <strong>{asString(task?.title, asString(task?.id, "Task"))}</strong>
                            <span className="project-overview-task-status">{asString(task?.status, "unknown")}</span>
                          </div>
                          <p className="placeholder-text">{previewText(task?.description, 180) || "No description provided."}</p>
                        </article>
                      ))}
                    </div>
                  )}
                </article>

                <article className="project-pane">
                  <div className="project-pane-head">
                    <h4>Artifacts</h4>
                  </div>
                  {artifacts.length === 0 ? (
                    <p className="placeholder-text">No initiative-local artifacts yet.</p>
                  ) : (
                    <div className="project-created-list">
                      {artifacts.map((artifact) => (
                        <article key={artifact.id} className="project-created-item">
                          <div className="project-overview-output-head">
                            <strong>Artifact</strong>
                          </div>
                          <p>{artifact.path}</p>
                        </article>
                      ))}
                    </div>
                  )}
                </article>
              </>
            ) : (
              <p className="placeholder-text">Select an initiative to inspect its details.</p>
            )}
          </section>
        </div>
      )}
    </section>
  );
}
