import React, { useCallback, useEffect, useRef, useState } from "react";
import { DesktopEmpty, DesktopFilter, DesktopSection } from "./DesktopSection";
import { DesktopWorkIcon } from "../work/DesktopWorkChrome";
import { desktopRequest, useDesktopData } from "./desktopData";
import { WorkPicker } from "../work/WorkPicker";

type Project = { id: string; name: string };
type Workflow = { id: string; name: string; projectId: string };
type TriggerConfig = { schedule?: string; secretId?: string; actions?: string[]; reviewStates?: string[]; branchPatterns?: string[] };
type Automation = {
  id: string; projectId: string; name: string; description?: string;
  workflowId: string; repositoryFullName: string; enabled: boolean; model?: string;
  trigger: { type: string; config: TriggerConfig }; taskMode: string; permissionsScope: string;
};
type Run = { id: string; projectId: string; automationId: string; status: string; summary?: string; startedAt: string };
const triggers = [
  { id: "manual", label: "Manual" }, { id: "cron", label: "Schedule" }, { id: "webhook", label: "Webhook" },
  { id: "github_pull_request", label: "GitHub pull request" }, { id: "github_pull_request_review", label: "GitHub review" }
];
const taskModes = [
  { id: "none", label: "Do not create tasks" }, { id: "create_task", label: "Create a task" },
  { id: "attach_to_existing_if_match", label: "Attach to a matching task" }, { id: "create_or_attach", label: "Create or attach" }
];
const scopes = [
  { id: "private", label: "Private" }, { id: "project_visible", label: "Project visible" },
  { id: "project_managed", label: "Project managed" }
];

type Starter = { name: string; icon: string; detail: string; trigger: Automation["trigger"] };
const starters: Starter[] = [
  { name: "Weekday mornings", icon: "calendar_today", detail: "Monday to Friday at 09:00",
    trigger: { type: "cron", config: { schedule: "0 9 * * 1-5" } } },
  { name: "Weekly check", icon: "date_range", detail: "Every Monday at 09:00",
    trigger: { type: "cron", config: { schedule: "0 9 * * 1" } } },
  { name: "Pull request updates", icon: "merge", detail: "When a PR opens or receives new commits",
    trigger: { type: "github_pull_request", config: { actions: ["opened", "synchronize"] } } },
  { name: "Changes requested", icon: "rate_review", detail: "When a reviewer requests changes",
    trigger: { type: "github_pull_request_review", config: { reviewStates: ["changes_requested"] } } },
  { name: "External event", icon: "webhook", detail: "When a webhook arrives",
    trigger: { type: "webhook", config: {} } }
];

function AutomationStarters({ choose }: { choose: (starter: Starter) => void }) {
  const [category, setCategory] = useState("All");
  const categories = ["All", "Schedule", "GitHub", "Webhook"];
  const visible = starters.filter(({ trigger }) => category === "All" ||
    (category === "Schedule" && trigger.type === "cron") ||
    (category === "GitHub" && trigger.type.startsWith("github_")) ||
    (category === "Webhook" && trigger.type === "webhook"));
  return <section className="automation-starters" aria-label="Trigger templates">
    <h2>When should a workflow run?</h2>
    <p>Pick a trigger, then choose the workflow and repository.</p>
    <DesktopFilter label="Trigger category" options={categories} value={category} onChange={setCategory} />
    <div className="automation-starter-list">
      {visible.map(starter => <button key={starter.name} type="button" onClick={() => choose(starter)}>
        <DesktopWorkIcon name={starter.icon} />
        <span><strong>{starter.name}</strong><small>{starter.detail}</small></span>
        <DesktopWorkIcon name="add" />
      </button>)}
    </div>
  </section>;
}

function AutomationEditor({ base, item, starter, workflows, onClose, saved }: {
  base: string; item?: Automation; starter?: Starter; workflows: Workflow[]; onClose: () => void; saved: () => void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [workflow, setWorkflow] = useState(item?.workflowId || workflows[0]?.id || "");
  const initialTrigger = item?.trigger ?? starter?.trigger;
  const [trigger, setTrigger] = useState(initialTrigger?.type || "manual");
  const [mode, setMode] = useState(item?.taskMode || "none");
  const [scope, setScope] = useState(item?.permissionsScope || "private");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  useEffect(() => { dialog.current?.showModal(); }, []);

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy) return;
    const values = new FormData(event.currentTarget);
    const value = (key: string) => String(values.get(key) || "").trim();
    const list = (key: string) => value(key).split(",").map(item => item.trim()).filter(Boolean);
    if (!value("name")) { setError("Enter a name."); return; }
    if (!/^[^/\s]+\/[^/\s]+$/.test(value("repository"))) { setError("Use the form owner/repository."); return; }
    if (!workflows.some(entry => entry.id === workflow)) { setError("Select an available workflow."); return; }
    const config: TriggerConfig = {};
    if (trigger === "cron") config.schedule = value("schedule");
    if (trigger === "webhook") config.secretId = value("secret");
    if (trigger === "github_pull_request" && value("actions")) config.actions = list("actions");
    if (trigger === "github_pull_request_review" && value("states")) config.reviewStates = list("states");
    if (value("branches")) config.branchPatterns = list("branches");
    setBusy(true);
    setError("");
    try {
      await desktopRequest(base + "/automations" + (item ? "/" + encodeURIComponent(item.id) : ""),
        item ? "PUT" : "POST", {
          name: value("name"), description: value("description") || undefined, enabled: values.has("enabled"),
          workflowId: workflow, repositoryFullName: value("repository"), trigger: { type: trigger, config },
          taskMode: mode, permissionsScope: scope, model: value("model") || undefined
        });
      saved();
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : "Could not save this automation.");
      setBusy(false);
    }
  }

  return <dialog className="desktop-automation-editor" ref={dialog} aria-labelledby="automation-title"
    onCancel={(event) => { event.preventDefault(); if (!busy) onClose(); }}>
    <form onSubmit={submit}>
      <h2 id="automation-title">{item ? "Edit Automation" : "New Automation"}</h2>
      <label>Name<input name="name" required defaultValue={item?.name ?? starter?.name} autoFocus placeholder="Review release notes" /></label>
      <label>Description<input name="description" defaultValue={item?.description} placeholder="Optional" /></label>
      <WorkPicker label="Workflow" value={workflow} options={workflows.map(entry => ({ id: entry.id, label: entry.name }))} onChange={setWorkflow} />
      <label>Repository<input name="repository" required defaultValue={item?.repositoryFullName} placeholder="owner/repository" /></label>
      <WorkPicker label="Trigger" value={trigger} options={triggers} onChange={setTrigger} />
      {trigger === "cron" && <label>Cron schedule<input name="schedule" required defaultValue={initialTrigger?.config.schedule} placeholder="0 9 * * 1-5" /></label>}
      {trigger === "webhook" && <label>Secret ID<input name="secret" required defaultValue={item?.trigger.config.secretId} /></label>}
      {trigger === "github_pull_request" && <label>Actions<input name="actions" defaultValue={initialTrigger?.config.actions?.join(", ")} placeholder="opened, synchronize" /></label>}
      {trigger === "github_pull_request_review" && <label>Review states<input name="states" defaultValue={initialTrigger?.config.reviewStates?.join(", ")} placeholder="approved, changes_requested" /></label>}
      {trigger.startsWith("github_") && <label>Branch patterns<input name="branches" defaultValue={item?.trigger.config.branchPatterns?.join(", ")} placeholder="main, release/*" /></label>}
      <WorkPicker label="Task" value={mode} options={taskModes} onChange={setMode} />
      <WorkPicker label="Access" value={scope} options={scopes} onChange={setScope} />
      <label>Model<input name="model" defaultValue={item?.model} placeholder="Workflow default" /></label>
      <label><input type="checkbox" name="enabled" defaultChecked={item?.enabled ?? true} /> Enabled</label>
      {error && <p role="alert">{error}</p>}
      <div className="desktop-section-actions">
        <button type="button" onClick={onClose} disabled={busy}>Cancel</button>
        <button className="desktop-primary" disabled={busy} type="submit">{busy ? "Saving…" : item ? "Save" : "Create"}</button>
      </div>
    </form>
  </dialog>;
}

export function DesktopAutomations({ project, openWorkflows }: { project: Project; openWorkflows: () => void }) {
  const base = "/v1/projects/" + encodeURIComponent(project.id);
  const load = useCallback(async () => {
    const [items, workflows, runs] = await Promise.all([
      desktopRequest<Automation[]>(base + "/automations"), desktopRequest<Workflow[]>(base + "/workflows"),
      desktopRequest<Run[]>(base + "/automation-runs")
    ]);
    const belongsToProject = (item: { projectId: string }) => item.projectId === project.id;
    return {
      items: items.filter(belongsToProject), workflows: workflows.filter(belongsToProject),
      runs: runs.filter(belongsToProject).sort((a, b) => Date.parse(b.startedAt) - Date.parse(a.startedAt))
    };
  }, [base, project.id]);
  const { data, busy, error, refresh } = useDesktopData(load, 15000);
  const [edit, setEdit] = useState<{ item?: Automation; starter?: Starter } | null>(null);
  const [running, setRunning] = useState(false);
  const [message, setMessage] = useState("");
  const create = <button type="button" className="desktop-primary" disabled={!data || busy}
    onClick={() => data?.workflows.length ? setEdit({}) : openWorkflows()}>
    {data && !data.workflows.length ? "Open Workflows" : "＋ New Automation"}
  </button>;

  async function run(item: Automation) {
    if (running) return;
    setRunning(true);
    setMessage("");
    try {
      const result = await desktopRequest<{ run: Run }>(base + "/automations/" + encodeURIComponent(item.id) + "/run",
        "POST", { actorId: "human:admin", input: {} });
      setMessage(item.name + " · " + result.run.status.replace(/_/g, " "));
      await refresh();
    } catch (reason) { setMessage(reason instanceof Error ? reason.message : "Could not start this automation."); }
    finally { setRunning(false); }
  }

  return <DesktopSection title="Automations" subtitle={project.name}
    actions={create} busy={busy} error={error} refresh={refresh}>
    {message && <p role="status">{message}</p>}
    {busy && !data && <p role="status">Loading automations…</p>}
    {data && !data.items.length && !data.workflows.length &&
      <DesktopEmpty icon="account_tree" title="Create a workflow first">
        A workflow defines the steps that an automation runs.
      </DesktopEmpty>}
    {data?.items.map(item => {
      const entries = data.runs.filter(run => run.automationId === item.id);
      return <article className="desktop-section-item" key={item.id}>
        <h2>{item.name}</h2>
        <p>{item.repositoryFullName} · {triggers.find(choice => choice.id === item.trigger.type)?.label} · {item.enabled ? "Enabled" : "Disabled"}</p>
        {item.description && <p>{item.description}</p>}
        <div className="desktop-section-actions">
          <button type="button" onClick={() => setEdit({ item })}>Edit</button>
          <button type="button" disabled={!item.enabled || running} onClick={() => void run(item)}>Run now</button>
        </div>
        <details>
          <summary>Run history ({entries.length})</summary>
          {!entries.length ? <p>No runs yet.</p> : entries.map(entry => <p key={entry.id}>
            {new Date(entry.startedAt).toLocaleString()} · {entry.status.replace(/_/g, " ")} {entry.summary}
          </p>)}
        </details>
      </article>;
    })}
    {data && data.workflows.length > 0 && <AutomationStarters choose={starter => setEdit({ starter })} />}
    {edit && data && <AutomationEditor base={base} workflows={data.workflows} {...edit}
      onClose={() => setEdit(null)} saved={() => { setEdit(null); void refresh(); }} />}
  </DesktopSection>;
}
