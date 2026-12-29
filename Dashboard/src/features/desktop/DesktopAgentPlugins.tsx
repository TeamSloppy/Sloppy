import React, { useEffect, useRef, useState } from "react";
import { fetchAgents } from "../../api";
import { DesktopFilter } from "./DesktopSection";
import { WorkPicker } from "../work/WorkPicker";
import { desktopRequest, useDesktopData } from "./desktopData";

const packages = "/v1/agent-plugins";
const registries = "/v1/agent-plugin-registries";
type Source = { kind: "url" | "upload" | "registry"; url?: string; uploadId?: string; registryId?: string; packageId?: string; version?: string };
type Field = { id: string; title: string; description?: string; required: boolean; kind: string; choices: string[]; defaultValue?: string };
type Manifest = { name: string; id: string; version: string; description?: string; inputs: Field[]; components: { skills: unknown[] } };
type Inspection = { id: string; manifest: Manifest; sha256: string; trust: string; warnings: string[] };
type Plan = { id: string; inspectionId: string; packageId: string; version: string; sha256: string; approvalHash: string;
  changes: { id: string; title: string; detail: string }[]; commands: { id: string; executable: string; arguments: string[] }[];
  requiresTrustConfirmation: boolean; requiresCommandApproval: boolean; warnings: string[] };
type Installed = { id: string; name: string; version: string; status: string; lastError?: string; source: Source };
type Registry = { id: string; name: string; baseURL: string; enabled: boolean; isDefault: boolean };
type CatalogItem = { id: string; registryId: string; name: string; latestVersion: string; description?: string; publisher?: string };
type Catalog = { packages: CatalogItem[]; warnings: string[]; nextCursor?: string };
type Operation = { id: string; progress: number; status: string; message: string };

const installed = () => desktopRequest<Installed[]>(packages);
const listRegistries = () => desktopRequest<Registry[]>(registries);
const originFor = (item: CatalogItem): Source => ({
  kind: "registry", registryId: item.registryId, packageId: item.id, version: item.latestVersion
});
function catalog(query: string, registryId: string, cursor?: string) {
  const params = new URLSearchParams({ search: query });
  if (registryId) params.set("registryId", registryId);
  if (cursor) params.set("cursor", cursor);
  return desktopRequest<Catalog>("/v1/agent-plugin-catalog?" + params);
}

function InstallReview({ inspection, pending, perform, cancel, complete }: {
  inspection: Inspection; pending: boolean; perform: (action: () => Promise<void>) => void;
  cancel: () => void; complete: (result: Operation) => void;
}) {
  const { data, error } = useDesktopData(fetchAgents);
  const { manifest } = inspection;
  const [agents, setAgents] = useState<string[]>([]);
  const [inputs, setInputs] = useState<Record<string, string>>(() => Object.fromEntries((manifest.inputs || []).map(field =>
    [field.id, field.defaultValue ?? (field.kind === "boolean" ? "false" : field.kind === "choice" ? field.choices[0] : "")])));
  const [plan, setPlan] = useState<Plan | null>(null);
  const [trust, setTrust] = useState(false);
  const [commands, setCommands] = useState(false);
  const ready = plan ? (!plan.requiresTrustConfirmation || trust) &&
    (!(plan.requiresCommandApproval || plan.commands.length > 0) || commands) :
    !(manifest.inputs || []).some(field => field.required && !inputs[field.id]?.trim());
  const update = (id: string, value: string) => setInputs(current => ({ ...current, [id]: value }));
  async function advance() {
    if (!plan) {
      const proposed = await desktopRequest<Plan>(packages + "/plans", "POST", { inspectionId: inspection.id, inputs, agentIds: agents });
      if (proposed.inspectionId !== inspection.id || proposed.sha256 !== inspection.sha256 || proposed.packageId !== manifest.id ||
          proposed.version !== manifest.version || !proposed.approvalHash) throw new Error("Package changed. Inspect it again before installing.");
      setPlan(proposed);
      return;
    }
    complete(await desktopRequest<Operation>(packages + "/install", "POST", {
      planId: plan.id, approvalHash: plan.approvalHash, trustConfirmed: trust, commandsApproved: commands
    }));
  }
  return <section className="desktop-pref-block">
    <h3>{manifest.name} · {manifest.version}</h3>
    <p>{manifest.description}</p>
    <small>{manifest.id} · {inspection.trust}</small>
    <code className="desktop-plugin-hash">{inspection.sha256}</code>
    {[...inspection.warnings, ...(plan?.warnings || [])].map((warning, index) => <p role="alert" key={index}>{warning}</p>)}
    {plan ? <>
      <h3>Changes</h3>
      {plan.changes.map(change => <p key={change.id}><strong>{change.title}</strong><small>{change.detail}</small></p>)}
      {(plan.requiresCommandApproval || plan.commands.length > 0) && <>
        <h3>Commands requiring approval</h3>
        {plan.commands.map(command => <pre key={command.id}>{JSON.stringify([command.executable, ...command.arguments])}</pre>)}
        <label className="desktop-pref-row">I approve these commands
          <input type="checkbox" checked={commands} disabled={pending || !plan.commands.length} onChange={event => setCommands(event.target.checked)} />
        </label>
      </>}
      {plan.requiresTrustConfirmation && <label className="desktop-pref-row">I trust this unverified ZIP source
        <input type="checkbox" checked={trust} disabled={pending} onChange={event => setTrust(event.target.checked)} />
      </label>}
    </> : <>
      {manifest.components?.skills?.length > 0 && <>
        <h3>Agents</h3>
        {error && <p role="alert">{error}</p>}
        {data?.filter(agent => !agent.isSystem).map(agent => {
          const id = String(agent.id);
          return <label className="desktop-pref-row" key={id}>{String(agent.displayName || id)}
            <input type="checkbox" checked={agents.includes(id)} disabled={pending}
              onChange={event => setAgents(event.target.checked ? [...agents, id] : agents.filter(value => value !== id))} />
          </label>;
        })}
      </>}
      {(manifest.inputs || []).map(field => <div key={field.id}>
        {field.kind === "choice" ? <WorkPicker label={field.title} value={inputs[field.id]}
          options={field.choices.map(value => ({ id: value, label: value }))} onChange={value => { if (!pending) update(field.id, value); }} /> :
          <label className="desktop-pref-row">{field.title}
            {field.kind === "boolean" ? <input type="checkbox" disabled={pending} checked={inputs[field.id] === "true"}
              onChange={event => update(field.id, String(event.target.checked))} /> :
            <input type={field.kind === "secret" ? "password" : "text"} autoComplete="off" disabled={pending}
              value={inputs[field.id] ?? ""} onChange={event => update(field.id, event.target.value)} />}
          </label>}
        {field.description && <small>{field.description}</small>}
      </div>)}
    </>}
    <div className="desktop-pref-actions">
      <button type="button" disabled={pending} onClick={cancel}>Cancel</button>
      {plan && <button type="button" disabled={pending} onClick={() => { setPlan(null); setCommands(false); setTrust(false); }}>Back</button>}
      <button className="desktop-prominent" type="button" disabled={pending || !ready}
        onClick={() => perform(advance)}>{plan ? "Install" : "Review"}</button>
    </div>
  </section>;
}

export function DesktopAgentPlugins({ children }: { children: React.ReactNode }) {
  const [tab, setTab] = useState("Installed");
  const [zipURL, setZipURL] = useState("");
  const input = useRef<HTMLInputElement>(null);
  const [query, setQuery] = useState("");
  const [registry, setRegistry] = useState("");
  const [name, setName] = useState("");
  const [url, setURL] = useState("");
  const [result, setResult] = useState<Catalog | null>(null);
  const [inspection, setInspection] = useState<Inspection | null>(null);
  const [operation, setOperation] = useState<Operation | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const list = useDesktopData(installed);
  const sources = useDesktopData(listRegistries);
  const running = operation?.status === "queued" || operation?.status === "running";
  const pending = busy || running;
  async function perform(action: () => Promise<void>) {
    if (pending) return;
    setError("");
    setBusy(true);
    try { await action(); }
    catch (failure) { setError(failure instanceof Error ? failure.message : "The operation failed."); }
    finally { setBusy(false); }
  }
  function finish(next: Operation) {
    setOperation(next);
    setInspection(null);
    setZipURL("");
    setTab("Installed");
    void list.refresh();
  }
  useEffect(() => {
    if (!operation || !running) return;
    let active = true;
    const timeout = setTimeout(() => {
      void desktopRequest<Operation>(packages + "/operations/" + encodeURIComponent(operation.id)).then(next => {
        if (!active) return;
        setOperation(next);
        if (next.status !== "running" && next.status !== "queued") void list.refresh();
      }).catch(() => {
        if (active) { setOperation(null); setError("Could not read the install status. Refresh the installed list."); }
      });
    }, 1400);
    return () => { active = false; clearTimeout(timeout); };
  }, [operation, running, list.refresh]);
  function loadStore(cursor?: string) {
    void perform(async () => {
      const next = await catalog(query.trim(), registry, cursor);
      setResult(current => cursor && current ? { ...next, packages: [...current.packages, ...next.packages] } : next);
    });
  }
  async function inspect(source: Source) {
    setOperation(null);
    setInspection(await desktopRequest<Inspection>(packages + "/inspections", "POST", { source }));
  }
  async function update(item: Installed) {
    const next = await catalog(item.id, item.source.registryId || "");
    const latest = next.packages.find(candidate => candidate.id === item.id && candidate.registryId === item.source.registryId);
    if (!latest || latest.latestVersion === item.version) { setError("No newer version found in this registry."); return; }
    await inspect(originFor(latest));
  }
  async function remove(item: Installed) {
    if (!window.confirm("Uninstall " + item.name + "? Modified components will be preserved.")) return;
    finish(await desktopRequest<Operation>(packages + "/" + encodeURIComponent(item.id) + "/uninstall", "POST", { forceModifiedComponents: false }));
  }
  return <div className="desktop-agent-plugins">
    <div className="desktop-preferences">
      <p>Install and manage agent skills, MCP servers, software, and Sloppy plugins.</p>
      {error && <p role="alert">{error}</p>}
      {pending && <p role="status">{running ? operation?.message : "Working…"}</p>}
      {running && <progress max={1} value={operation.progress} />}
      {!running && operation && <p role="status">{operation.status} · {operation.message}</p>}
      {inspection ? <InstallReview inspection={inspection} pending={pending} perform={perform} complete={finish}
        cancel={() => { setInspection(null); setError(""); }} /> : <>
        <DesktopFilter label="Agent Plugins" options={["Installed", "Store", "Registries"]} value={tab} onChange={next => {
          if (pending) return;
          setError(""); setTab(next);
          if (next === "Store" && !result) loadStore();
        }} />
        {tab === "Installed" && <>
          <form className="desktop-pref-row" onSubmit={event => { event.preventDefault(); void perform(() => inspect({ kind: "url", url: zipURL.trim() })); }}>
            <input ref={input} hidden type="file" accept=".zip,application/zip" onChange={event => {
              const file = event.target.files?.[0];
              event.target.value = "";
              if (file) void perform(async () => {
                const upload = await desktopRequest<{ id: string }>(packages + "/uploads", "POST", file.slice(0, file.size, "application/zip"));
                await inspect({ kind: "upload", uploadId: upload.id });
              });
            }} />
            <button type="button" disabled={pending} onClick={() => input.current?.click()}>Install ZIP…</button>
            <input type="url" aria-label="Plugin ZIP URL" value={zipURL} placeholder="https://example.com/plugin.zip"
              onChange={event => setZipURL(event.target.value)} disabled={pending} required />
            <button type="submit" disabled={pending || !zipURL.trim()}>Install from URL</button>
          </form>
          <div className="desktop-pref-row"><small>Installed packages</small>
            <button onClick={list.refresh} type="button" disabled={pending || list.busy}>Refresh</button></div>
          {list.error && <p role="alert">{list.error}</p>}
          {list.busy && <p role="status">Loading packages…</p>}
          {!list.busy && !list.error && !list.data?.length && <div className="desktop-usage-empty">
            <span className="material-symbols-rounded" aria-hidden="true">package_2</span>
            <h3>No Agent Plugins</h3><p>Install a ZIP, URL, or package from Store.</p>
          </div>}
          {list.data?.map(item => <article key={item.id} className="desktop-pref-block">
            <strong>{item.name}</strong><small>{item.version} · {item.status}</small>
            {item.lastError && <p role="alert">{item.lastError}</p>}
            <div className="desktop-pref-actions">
              {item.source.kind === "registry" && <button type="button" disabled={pending}
                onClick={() => perform(() => update(item))}>Check for update</button>}
              <button type="button" disabled={pending} onClick={() => perform(() => remove(item))}>Uninstall</button>
            </div>
          </article>)}
        </>}
        {tab === "Store" && <>
          <form className="desktop-pref-row" onSubmit={event => { event.preventDefault(); loadStore(); }}>
            <input type="search" aria-label="Search store" placeholder="Search packages" disabled={pending} value={query}
              onChange={event => { setQuery(event.target.value); setResult(null); }} />
            <button type="submit" disabled={pending}>Search</button>
          </form>
          <WorkPicker label="Registry" value={registry} onChange={value => { if (!pending) { setRegistry(value); setResult(null); } }}
            options={[{ id: "", label: "All registries" }, ...(sources.data || []).map(item => ({ id: item.id, label: item.name }))]} />
          {result?.warnings.map((warning, index) => <p role="alert" key={index}>{warning}</p>)}
          {result && !result.packages.length && <p>No matching packages.</p>}
          {result?.packages.map(item => <article key={item.registryId + ":" + item.id} className="desktop-pref-block">
            <strong>{item.name}</strong>
            <small>{item.latestVersion} · {item.publisher || item.registryId}</small>
            <p>{item.description}</p>
            <button type="button" onClick={() => perform(() => inspect(originFor(item)))} disabled={pending}>Inspect package</button>
          </article>)}
          {result?.nextCursor && <button type="button" onClick={() => loadStore(result.nextCursor)} disabled={pending}>Load more</button>}
        </>}
        {tab === "Registries" && <>
          {sources.error && <p role="alert">{sources.error}</p>}
          {sources.data?.map(item => <article key={item.id} className="desktop-pref-block">
            <strong>{item.name}</strong><small>{item.baseURL}</small>
            <div className="desktop-pref-actions">
              <button disabled={pending} type="button" onClick={() => perform(async () => {
                await desktopRequest(registries + "/" + encodeURIComponent(item.id), "PUT", {
                  name: item.name, baseURL: item.baseURL, enabled: !item.enabled, isDefault: item.isDefault
                });
                setResult(null); await sources.refresh();
              })}>{item.enabled ? "Disable" : "Enable"}</button>
              {!item.isDefault && <button type="button" disabled={pending} onClick={() => perform(async () => {
                if (!window.confirm("Remove the " + item.name + " registry?")) return;
                await desktopRequest(registries + "/" + encodeURIComponent(item.id), "DELETE");
                if (registry === item.id) setRegistry("");
                setResult(null); await sources.refresh();
              })}>Remove</button>}
            </div>
          </article>)}
          <form className="desktop-pref-block" onSubmit={event => {
            event.preventDefault();
            void perform(async () => {
              await desktopRequest(registries, "POST", { name: name.trim(), baseURL: url.trim(), enabled: true, isDefault: false });
              setResult(null); setName(""); setURL(""); await sources.refresh();
            });
          }}>
            <label className="desktop-pref-row">Registry name<input value={name} onChange={event => setName(event.target.value)} required /></label>
            <label className="desktop-pref-row">Registry URL<input type="url" value={url} onChange={event => setURL(event.target.value)} required /></label>
            <button type="submit" disabled={pending || !name.trim() || !url.trim()}>Add registry</button>
          </form>
        </>}
      </>}
    </div>
    {!inspection && <details className="desktop-provider-sources">
      <summary>Legacy plugin connections</summary>{children}
    </details>}
  </div>;
}
