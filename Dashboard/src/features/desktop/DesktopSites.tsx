import React, { useRef, useState } from "react";
import { resolveApiBase } from "../../shared/api/httpClient";
import { DesktopEmpty, DesktopFilter, DesktopSection } from "./DesktopSection";
import { desktopRequest, useDesktopData } from "./desktopData";

type Site = { id: string; slug: string; title: string; path: string; visibility: "public" | "private" };
const loadSites = () => desktopRequest<{ sites: Site[] }>("/v1/sites");

export function DesktopSites({ onCreate }: { onCreate: () => void }) {
  const { data, busy, error, refresh } = useDesktopData(loadSites);
  const [query, setQuery] = useState("");
  const [editing, setEditing] = useState<Site | null>(null);
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState("");
  const dialog = useRef<HTMLDialogElement>(null);
  const sites = (data?.sites || []).filter((item) => (item.title + " " + item.slug).toLowerCase().includes(query.trim().toLowerCase()));

  async function perform(site: Site, action: "open" | "save" | "delete") {
    const path = "/v1/sites/" + encodeURIComponent(site.id);
    setMessage("");
    setSaving(true);
    try {
      if (action === "open") {
        const { url } = await desktopRequest<{ url: string }>(path + "/launch", "POST", {});
        const address = new URL(url, resolveApiBase());
        if (!["http:", "https:"].includes(address.protocol)) throw new Error("Could not open this site.");
        window.open(address.href, "_blank", "noopener,noreferrer");
      } else {
        if (action === "delete") await desktopRequest(path, "DELETE");
        else await desktopRequest(path, "PATCH", { title: site.title, slug: site.slug, visibility: site.visibility });
        dialog.current?.close();
        setEditing(null);
        await refresh();
      }
    } catch (reason) {
      setMessage(reason instanceof Error ? reason.message : "The site could not be updated.");
    } finally { setSaving(false); }
  }

  return <DesktopSection title="Sites" subtitle="Turn your projects into live static websites" error={error}
    busy={busy} refresh={refresh} actions={<button type="button" className="desktop-primary" onClick={onCreate}>＋ Create</button>}>
    {message && !editing && <p role="alert">{message}</p>}
    <input type="search" aria-label="Search sites" placeholder="Search sites" value={query} onChange={(event) => setQuery(event.target.value)} />
    {!data && busy && <p role="status">Loading sites…</p>}
    {data && !sites.length && <DesktopEmpty icon="language" title={query ? "No matching sites" : "No sites yet"}>
      {query ? "Try another name." : "Create a site with your agent to see it here."}
    </DesktopEmpty>}
    {sites.map((site) => <article key={site.id} className="desktop-section-item">
      <h2>{site.title}</h2><p>{site.path} · {site.visibility}</p>
      <div className="desktop-section-actions">
        <button type="button" disabled={saving} onClick={() => void perform(site, "open")}>Open in browser ↗</button>
        <button type="button" disabled={saving} onClick={() => {
          setMessage(""); setEditing(site); dialog.current?.showModal();
        }}>Edit</button>
        <button type="button" disabled={saving} onClick={() => {
          if (window.confirm(`Delete “${site.title}” and its published files?`)) void perform(site, "delete");
        }}>Delete</button>
      </div>
    </article>)}
    <dialog ref={dialog} aria-label="Edit site" onClose={() => { setEditing(null); setMessage(""); }}>
      {editing && <form onSubmit={(event) => { event.preventDefault(); void perform(editing, "save"); }}>
        <h2>Edit site</h2>
        <label>Title<input required value={editing.title} onChange={(event) => setEditing({ ...editing, title: event.target.value })} /></label>
        <label>Slug<input required value={editing.slug} onChange={(event) => setEditing({ ...editing, slug: event.target.value })} /></label>
        <DesktopFilter label="Access" value={editing.visibility} options={["private", "public"]}
          onChange={(value) => setEditing({ ...editing, visibility: value === "private" ? "private" : "public" })} />
        {message && <p role="alert">{message}</p>}
        <div className="desktop-section-actions">
          <button type="button" onClick={() => dialog.current?.close()}>Cancel</button>
          <button type="submit" className="desktop-primary" disabled={saving}>Save</button>
        </div>
      </form>}
    </dialog>
  </DesktopSection>;
}
