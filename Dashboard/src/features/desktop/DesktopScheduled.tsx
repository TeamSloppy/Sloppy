import React, { useState } from "react";
import { fetchAgents, fetchAgentCronTasks, updateAgentCronTask } from "../../api";
import { DesktopEmpty, DesktopFilter, DesktopSection } from "./DesktopSection";
import { useDesktopData } from "./desktopData";
import { WorkPicker } from "../work/WorkPicker";
import { AgentCronTab } from "../agents/components/AgentCronTab";

async function loadScheduled() {
  const agents = await fetchAgents();
  if (!agents) throw new Error("Could not load agents.");
  const results = await Promise.all(agents.map(async (agent) => {
    const agentId = String(agent.id);
    const tasks = await fetchAgentCronTasks(agentId);
    if (!tasks) throw new Error(`Could not load schedules for ${agent.displayName || agentId}.`);
    return tasks.map((task) => ({
      id: String(task.id), agentId, name: String(agent.displayName || agentId),
      schedule: String(task.schedule), command: String(task.command), enabled: task.enabled === true,
      channelId: String(task.channelId || ""), updatedAt: String(task.updatedAt)
    }));
  }));
  return {
    agents: agents.map((agent) => ({ id: String(agent.id), label: String(agent.displayName || agent.id) })),
    tasks: results.flat().sort((a, b) => Date.parse(b.updatedAt) - Date.parse(a.updatedAt))
  };
}

export function DesktopScheduled({ onManage }: { onManage: (agentId: string) => void }) {
  const { data, error, busy, refresh } = useDesktopData(loadScheduled);
  const [filter, setFilter] = useState("All");
  const [agent, setAgent] = useState("");
  const [query, setQuery] = useState("");
  const [creating, setCreating] = useState("");
  const [selected, setSelected] = useState("");
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState("");
  const matches = (data?.tasks || []).filter((task) => (!agent || task.agentId === agent) &&
    [task.name, task.command, task.schedule, task.channelId].join(" ").toLowerCase().includes(query.trim().toLowerCase()));
  const tasks = matches.filter(task => filter === "All" || task.enabled === (filter === "Active"));
  const active = matches.filter(task => task.enabled).length;
  const current = tasks.find((task) => task.agentId + "/" + task.id === selected) || tasks[0];

  async function toggle() {
    if (!current) return;
    setSaving(true);
    setMessage("");
    try {
      if (!await updateAgentCronTask(current.agentId, current.id, { enabled: !current.enabled })) {
        throw new Error("Could not change this schedule.");
      }
      await refresh();
    } catch (reason) {
      setMessage(reason instanceof Error ? reason.message : "Could not change this schedule.");
    } finally { setSaving(false); }
  }

  const create = () => setCreating(agent || current?.agentId || data?.agents[0]?.id || "");
  return <>
    <DesktopSection title="Scheduled" busy={busy} error={error} refresh={refresh}
      subtitle="Automate recurring work" heading="Scheduled tasks"
      actions={<button className="desktop-primary" type="button" disabled={!data?.agents.length} onClick={create}>＋ Create</button>}>
    <div className="desktop-section-split">
      <section>
        <input type="search" aria-label="Search scheduled tasks" placeholder="Search by task, agent, or schedule" value={query} onChange={event => setQuery(event.target.value)} />
        <DesktopFilter label="Scheduled tasks" options={["All", "Active", "Paused"]} value={filter}
          counts={[matches.length, active, matches.length - active]} onChange={setFilter} />
        {!!data?.tasks.length && <WorkPicker label="Agent" value={agent} options={[{ id: "", label: "All agents" }, ...data.agents]} onChange={setAgent} />}
        {!data && busy && <p role="status">Loading schedules…</p>}
        {data && !tasks.length && <DesktopEmpty icon="calendar_clock" title={data.tasks.length ? "No matching tasks" : "No scheduled tasks"}>
          {data.tasks.length ? "Change your search or filters." : "Create a recurring task and Sloppy will run it for you."}
        </DesktopEmpty>}
        {tasks.map((task) => <button key={task.agentId + "/" + task.id} className="desktop-list-item" type="button"
          aria-pressed={current === task} onClick={() => setSelected(task.agentId + "/" + task.id)}>
          <strong>{task.command}</strong><small>{task.name} · {task.schedule}</small>
        </button>)}
      </section>
      <section>
        {current ? <>
          <h2>{current.command}</h2>
          <p>{current.name} · {current.enabled ? "Active" : "Paused"}</p>
          <p>{current.schedule}</p><p>{current.channelId}</p>
          <div className="desktop-section-actions">
            <button type="button" disabled={saving} onClick={() => void toggle()}>{current.enabled ? "Pause" : "Resume"}</button>
            <button type="button" onClick={() => onManage(current.agentId)}>Open automations</button>
          </div>
          {message && <p role="alert">{message}</p>}
        </> : <DesktopEmpty icon="history" title="Select a scheduled task">Choose a task to review its schedule, delivery channel, and controls.</DesktopEmpty>}
      </section>
    </div>
    </DesktopSection>
    {creating && <AgentCronTab agentId={creating} onCreateClose={() => { setCreating(""); void refresh(); }} />}
  </>;
}
