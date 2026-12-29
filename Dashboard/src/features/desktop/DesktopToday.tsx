import React, { useRef, useState } from "react";
import { DesktopSection } from "./DesktopSection";
import { desktopRequest, useDesktopData } from "./desktopData";

type Slot = { start: string; end: string; timeZone: string };
type Task = { id: string; title: string; completed: boolean; revision: number; slot?: Slot };
type Planner = { items: Task[]; reminders: Array<{ id: string; title: string }> };
const fetchPlanner = () => desktopRequest<Planner>("/v1/planner");
const timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
const clock = new Intl.DateTimeFormat(undefined, { hour: "2-digit", minute: "2-digit" });

function localTime(date: Date) {
  return new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
}

export function DesktopToday() {
  const { data, busy, error, refresh } = useDesktopData(fetchPlanner, 15000);
  const [day, setDay] = useState(() => localTime(new Date()).slice(0, 10));
  const [title, setTitle] = useState("");
  const [editing, setEditing] = useState<Task | null>(null);
  const [scheduled, setScheduled] = useState(false);
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState("");
  const dialog = useRef<HTMLDialogElement>(null);
  const start = new Date(day + "T00:00");
  const end = new Date(start);
  end.setDate(end.getDate() + 1);
  const blocks = (data?.items || []).filter((task) => task.slot && new Date(task.slot.start) < end && new Date(task.slot.end) > start)
    .sort((a, b) => Date.parse(a.slot!.start) - Date.parse(b.slot!.start));
  const inbox = (data?.items || []).filter((task) => !task.slot);
  const completed = inbox.filter((task) => task.completed);

  async function save(path: string, method: "POST" | "PATCH", body: unknown) {
    if (saving) return;
    setSaving(true);
    setMessage("");
    try {
      const result = await desktopRequest<Task>("/v1/planner/items" + path, method, body);
      if (!path) setTitle("");
      if (editing) {
        dialog.current?.close();
        if (result.slot) setDay(localTime(new Date(result.slot.start)).slice(0, 10));
      }
    } catch (reason) {
      setMessage(reason instanceof Error ? reason.message : "Could not save your task.");
    } finally {
      await refresh();
      setSaving(false);
    }
  }

  function edit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!editing) return;
    const values = new FormData(event.currentTarget);
    const from = String(values.get("start"));
    const to = String(values.get("end"));
    if (scheduled && !(new Date(to) > new Date(from))) {
      setMessage("End must be after start.");
      return;
    }
    const slot = scheduled ? {
      start: new Date(from).toISOString(), end: new Date(to).toISOString(), timeZone
    } : null;
    void save("/" + encodeURIComponent(editing.id), "PATCH", {
      revision: editing.revision, draft: { title: String(values.get("title")).trim(), slot }
    });
  }

  function section(heading: string, tasks: Task[], empty: string) {
    return <section className="desktop-day-group">
      <h2>{heading}</h2>
      {!tasks.length && <p>{empty}</p>}
      {tasks.map((task) => <div key={task.id}>
        <input type="checkbox" checked={task.completed} disabled={saving} aria-label={`Complete ${task.title}`}
          onChange={() => void save("/" + encodeURIComponent(task.id) + "/completion", "POST",
            { revision: task.revision, completed: !task.completed })} />
        <button type="button" disabled={saving} onClick={() => {
          setEditing(task);
          setScheduled(Boolean(task.slot));
          setMessage("");
          dialog.current?.showModal();
        }}>{task.title}</button>
        {task.slot && <small>{clock.format(new Date(task.slot.start))} – {clock.format(new Date(task.slot.end))}</small>}
      </div>)}
    </section>;
  }

  return <DesktopSection title="Today" error={error} busy={busy} refresh={refresh}>
    <label className="desktop-day-picker">Planner date
      <input type="date" value={day} onChange={(event) => { if (event.target.value) setDay(event.target.value); }} />
    </label>
    <p>{timeZone}</p>
    <form className="desktop-day-add" onSubmit={(event) => {
      event.preventDefault();
      if (title.trim()) void save("", "POST", { title: title.trim() });
    }}>
      <input aria-label="New task" placeholder="New task" value={title} onChange={(event) => setTitle(event.target.value)} disabled={saving} />
      <button type="submit" className="desktop-primary" disabled={saving || !title.trim()}>Add</button>
    </form>
    {message && !editing && <p role="alert">{message}</p>}
    {!data && busy && <p role="status">Loading planner…</p>}
    {data && <>
      {!!data.reminders.length && <section><h2>Reminders</h2>{data.reminders.map((item) => <p key={item.id}>Slot ended · {item.title}</p>)}</section>}
      {section("Schedule", blocks, "No time blocks for this day.")}
      {section("Inbox", inbox.filter((task) => !task.completed), "No unscheduled tasks.")}
      {!!completed.length && section("Completed inbox tasks", completed, "")}
    </>}
    <dialog ref={dialog} aria-label="Edit task" onClose={() => { setEditing(null); setMessage(""); }}
      onCancel={(event) => { if (saving) event.preventDefault(); }}>
      {editing && <form onSubmit={edit}>
        <h2>Edit task</h2>
        <label>Task title<input name="title" defaultValue={editing.title} required /></label>
        <label><input type="checkbox" checked={scheduled} onChange={(event) => setScheduled(event.target.checked)} /> Schedule a time block</label>
        {scheduled && <>
          <label>Starts<input name="start" type="datetime-local" required defaultValue={editing.slot ? localTime(new Date(editing.slot.start)) : day + "T09:00"} /></label>
          <label>Ends<input name="end" type="datetime-local" required defaultValue={editing.slot ? localTime(new Date(editing.slot.end)) : day + "T10:00"} /></label>
          <small>{timeZone}</small>
        </>}
        {message && <p role="alert">{message}</p>}
        <div className="desktop-section-actions">
          <button type="button" disabled={saving} onClick={() => dialog.current?.close()}>Cancel</button>
          <button type="submit" className="desktop-primary" disabled={saving}>Save</button>
        </div>
      </form>}
    </dialog>
  </DesktopSection>;
}
