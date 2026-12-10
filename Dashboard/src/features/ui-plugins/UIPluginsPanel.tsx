import { useEffect, useRef, useState } from "react";
import { createUIPluginsClient, type UIPluginInstallation, type UIPluginPreview, type UIPluginPermission } from "../../shared/api/coreApi";
import type { UIPluginHealth } from "../../shared/api/uiPlugins";
import { makeReferencePluginDocument, ReferencePluginFrame, referencePluginId, referencePluginVersion } from "./ReferencePluginFrame";
import "./uiPluginsPanel.css";

const archiveLimit = 2 * 1024 * 1024;

function capabilityLabel(capability: string) {
  switch (capability) {
    case "core.health.read": return "Read Core health";
    case "background.schedule": return "Run scheduled Core refresh";
    default: return capability;
  }
}

function PermissionRow({ permission, checked, unavailable, disabled, onChange }: {
  permission: UIPluginPermission;
  checked: boolean;
  unavailable?: boolean;
  disabled: boolean;
  onChange: (enabled: boolean) => void;
}) {
  return (
    <label className="ui-plugins-permission">
      <input type="checkbox" checked={checked} disabled={disabled || unavailable} onChange={(event) => onChange(event.target.checked)} />
      <span>
        <strong>{capabilityLabel(permission.capability)}</strong>
        <small>{unavailable ? "Unsupported by this Core" : permission.required ? "Required to open the plugin" : "Optional"}</small>
        <small>{permission.reason}</small>
      </span>
    </label>
  );
}

export function UIPluginsPanel({ onClose }: { onClose: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const request = useRef<AbortController | null>(null);
  const [api] = useState(createUIPluginsClient);
  const [plugins, setPlugins] = useState<UIPluginInstallation[] | null>(null);
  const [preview, setPreview] = useState<UIPluginPreview | null>(null);
  const [grants, setGrants] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [selected, setSelected] = useState<string | null>(null);
  const [health, setHealth] = useState<UIPluginHealth | null>(null);

  const [webDocument, setWebDocument] = useState<Awaited<ReturnType<typeof makeReferencePluginDocument>> | null>(null);

  function run(operation: (signal: AbortSignal) => Promise<void>) {
    if (request.current) return;
    const controller = new AbortController();
    request.current = controller;
    setBusy(true);
    setError("");
    setNotice("");
    void operation(controller.signal).catch((failure: unknown) => {
      if (!controller.signal.aborted) setError(failure instanceof Error ? failure.message : "Plugin request failed.");
    }).finally(() => {
      if (request.current === controller) {
        request.current = null;
        setBusy(false);
      }
    });
  }

  function reload() {
    setWebDocument(null);
    run(async (signal) => setPlugins(await api.list(signal)));
  }

  useEffect(() => {
    const surface = dialog.current;
    surface?.showModal();
    reload();
    return () => {
      request.current?.abort();
      request.current = null;
      surface?.close();
    };
    // The panel owns one Core destination and one request lifetime per mount.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  function addOrReplace(plugin: UIPluginInstallation) {
    setPlugins((previous) => [...(previous ?? []).filter(({ manifest }) => manifest.id !== plugin.manifest.id), plugin]
      .sort((a, b) => a.manifest.name.localeCompare(b.manifest.name)));
  }

  function inspect(file: File) {
    setWebDocument(null);
    setPreview(null);
    setGrants([]);
    run(async (signal) => {
      if (file.size === 0 || file.size > archiveLimit) throw new Error("Choose a non-empty ZIP of at most 2 MiB.");
      const bytes = new Uint8Array(await file.arrayBuffer());
      signal.throwIfAborted();
      let binary = "";
      for (let offset = 0; offset < bytes.length; offset += 16384) {
        binary += String.fromCharCode(...bytes.subarray(offset, offset + 16384));
      }
      setPreview(await api.preview(btoa(binary), signal));
    });
  }

  function activate(draft: UIPluginPreview) {
    run(async (signal) => {
      const installed = await api.activate(draft.previewId, grants, signal);
      addOrReplace(installed);
      setSelected(null);
      setHealth(null);
      setPreview(null);
      setGrants([]);
      setNotice(`${installed.manifest.name} installed.`);
    });
  }

  function changeGrant(plugin: UIPluginInstallation, capability: string, checked: boolean) {
    setWebDocument(null);
    const next = checked ? [...plugin.grants, capability] : plugin.grants.filter((value) => value !== capability
      && !(capability === "core.health.read" && value === "background.schedule"));
    if (selected === plugin.manifest.id && !next.includes("core.health.read")) {
      setSelected(null);
      setHealth(null);
    }
    run(async (signal) => {
      addOrReplace(await api.update(plugin.manifest.id, next, signal));
      setNotice(`Permissions updated for ${plugin.manifest.name}.`);
    });
  }

  function exportArchive(manifest: UIPluginInstallation["manifest"]) {
    run(async (signal) => {
      const base64 = await api.archive(manifest.id, signal);
      const binary = atob(base64);
      const url = URL.createObjectURL(new Blob([Uint8Array.from(binary, (char) => char.charCodeAt(0))], { type: "application/zip" }));
      const link = document.createElement("a");
      link.href = url;
      link.download = `${manifest.id}-${manifest.version}.sloppy-plugin.zip`;
      link.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
      setNotice(`ZIP exported for ${manifest.name}.`);
    });
  }

  function showHealth(id: string, refresh = false) {
    setWebDocument(null);
    setSelected(id);
    setHealth(null);
    run(async (signal) => setHealth(await (refresh ? api.refresh(id, signal) : api.health(id, signal))));
  }

  function openWebPanel() {
    setSelected(null);
    setHealth(null);
    run(async (signal) => {
      const html = await makeReferencePluginDocument(await api.panel(referencePluginId, signal));
      signal.throwIfAborted();
      setWebDocument(html);
    });
  }

  function dismiss() {
    dialog.current?.close();
    onClose();
  }

  return (
    <dialog ref={dialog} className="ui-plugins-panel" aria-labelledby="ui-plugins-heading" onCancel={(event) => {
      event.preventDefault();
      dismiss();
    }}>
      <header className="ui-plugins-header">
        <h2 id="ui-plugins-heading">Plugins</h2>
        <button type="button" className="ui-plugins-button" onClick={dismiss}>Close</button>
      </header>
      <div className="ui-plugins-content">
        <p>Manage ZIP packages on the connected Core. The reviewed Server Status web panel can run here. Other packages can use the built-in Core snapshot when authorized.</p>
        <div className="ui-plugins-import">
          <label htmlFor="ui-plugins-file">Import plugin ZIP</label>
          <input id="ui-plugins-file" type="file" accept=".zip,application/zip" disabled={busy || plugins === null} onChange={(event) => {
            const file = event.currentTarget.files?.[0];
            event.currentTarget.value = "";
            if (file) inspect(file);
          }} />
        </div>
        {busy && <p role="status">Working…</p>}
        {error && <p role="alert" className="ui-plugins-error">{error}</p>}
        {notice && <p role="status">{notice}</p>}
        {preview && <section className="ui-plugins-section" aria-labelledby="ui-plugins-preview">
          <h3 id="ui-plugins-preview">Review import</h3>
          <strong>{preview.manifest.name} · {preview.manifest.version}</strong>
          <p>{preview.manifest.description}</p>
          <p>Publisher not verified. Nothing runs during preview. Select only permissions you want to grant.</p>
          {(plugins ?? []).some((plugin) => plugin.manifest.id === preview.manifest.id) && <p>This replaces the installed package and its current grants.</p>}
          {preview.manifest.permissions.map((permission) => <PermissionRow key={permission.capability}
            permission={permission} checked={grants.includes(permission.capability)} disabled={busy}
            unavailable={!preview.supportedCapabilities.includes(permission.capability)}
            onChange={(checked) => setGrants((previous) => checked ? [...previous, permission.capability] : previous.filter((value) => value !== permission.capability))} />)}
          <div className="ui-plugins-actions">
            <button type="button" className="settings-primary-action" disabled={busy || preview.manifest.permissions.some((item) => item.required && !grants.includes(item.capability))} onClick={() => activate(preview)}>
              Install with selected permissions
            </button>
            <button type="button" className="ui-plugins-button" disabled={busy} onClick={() => { setPreview(null); setGrants([]); setError(""); }}>Cancel import</button>
          </div>
        </section>}
        <section className="ui-plugins-section" aria-labelledby="ui-plugins-installed">
          <div className="ui-plugins-actions ui-plugins-installed-header">
            <h3 id="ui-plugins-installed">Installed</h3>
            <button type="button" className="ui-plugins-button" onClick={reload} disabled={busy}>Reload list</button>
          </div>
          {plugins?.length === 0 && <p>No plugins installed.</p>}
          {plugins?.map((plugin) => <article key={plugin.manifest.id} className="ui-plugins-installed" aria-label={plugin.manifest.name}>
            <h4>{plugin.manifest.name} · {plugin.manifest.version}</h4>
            <p>{plugin.manifest.description}</p>
            {plugin.manifest.permissions.map((permission) => <PermissionRow key={permission.capability}
              permission={permission} checked={plugin.grants.includes(permission.capability)} disabled={busy || preview !== null}
              unavailable={!api.supports(permission.capability)} onChange={(checked) => changeGrant(plugin, permission.capability, checked)} />)}
            {plugin.grants.includes("background.schedule") && plugin.grants.includes("core.health.read") && <p>Background refresh enabled on Core.</p>}
            <div className="ui-plugins-actions">
              {plugin.manifest.id === referencePluginId && plugin.manifest.version === referencePluginVersion && plugin.grants.includes("core.health.read") && !preview && (
                <button type="button" className="ui-plugins-button" disabled={busy} onClick={() => webDocument ? setWebDocument(null) : openWebPanel()}>{webDocument ? "Close web panel" : "Open web panel"}</button>
              )}
              {plugin.grants.includes("core.health.read") && <button type="button" className="ui-plugins-button" disabled={busy} onClick={() => showHealth(plugin.manifest.id)}>Read Core snapshot</button>}
              <button type="button" className="ui-plugins-button" disabled={busy} onClick={() => exportArchive(plugin.manifest)}>Export ZIP</button>
            </div>
            {webDocument && plugin.manifest.id === referencePluginId && plugin.grants.includes("core.health.read") && (
              <ReferencePluginFrame pluginDocument={webDocument} api={api} onNavigation={() => {
                setWebDocument(null);
                setError("The web panel closed after an unexpected navigation.");
              }} />
            )}
            {selected === plugin.manifest.id && plugin.grants.includes("core.health.read") && <section aria-label="Core snapshot">
              {health && <p role="status">{health.snapshot ? `${health.stale ? "Stale snapshot" : "Core is online"} · ${health.snapshot.version} · ${new Date(health.snapshot.updatedAt).toLocaleString()}` : "No Core snapshot yet."}</p>}
              <button type="button" className="ui-plugins-button" disabled={busy} onClick={() => showHealth(plugin.manifest.id, true)}>Refresh now</button>
            </section>}
          </article>)}
        </section>
      </div>
    </dialog>
  );
}
