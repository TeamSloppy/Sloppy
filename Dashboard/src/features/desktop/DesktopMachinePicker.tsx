import React, { useEffect, useRef, useState } from "react";
import { resolveApiBase } from "../../shared/api/httpClient";
import { DesktopWorkIcon as Icon } from "../work/DesktopWorkChrome";

type Directory = Awaited<ReturnType<NonNullable<Window["sloppyDesktop"]>["directory"]>>;

export function DesktopMachinePicker({ sidebar = false }: { sidebar?: boolean }) {
  const [directory, setDirectory] = useState<Directory>(null);
  const [loading, setLoading] = useState(false);
  const [failed, setFailed] = useState(false);
  const details = useRef<HTMLDetailsElement>(null);
  const revision = useRef(0);
  const desktop = window.sloppyDesktop;
  const config = window.__SLOPPY_CONFIG__;
  const current = config?.desktopInstance || new URL(resolveApiBase()).hostname;

  useEffect(() => {
    function dismiss(event: PointerEvent) {
      if (details.current?.open && !details.current.contains(event.target as Node)) details.current.open = false;
    }
    document.addEventListener("pointerdown", dismiss);
    return () => { document.removeEventListener("pointerdown", dismiss); revision.current++; };
  }, []);

  async function load() {
    if (!desktop) return;
    const request = ++revision.current;
    setLoading(true);
    setFailed(false);
    try {
      const data = await desktop.directory();
      if (request === revision.current) setDirectory(data);
    } catch { if (request === revision.current) setFailed(true); }
    finally { if (request === revision.current) setLoading(false); }
  }

  function choose(callback: () => void) {
    if (details.current) details.current.open = false;
    callback();
  }

  if (!desktop) return null;
  return <details ref={details} className={`desktop-machine-picker ${sidebar ? "sidebar-machine-picker" : "composer-machine-picker"}`}
    onToggle={() => { if (details.current?.open) void load(); }} onKeyDown={(event) => {
      if (event.key === "Escape" && details.current?.open) {
        event.stopPropagation();
        details.current.open = false;
        details.current.querySelector("summary")?.focus();
      }
    }}>
    <summary className={sidebar ? undefined : "desktop-composer-server"} aria-label={`${sidebar ? "Instances" : "Change server"}`} title={current}>
      <Icon name={sidebar ? "layers" : "computer"} /><span className="desktop-machine-current">{current}</span><Icon name="expand_more" />
    </summary>
    <div className="desktop-machine-menu" aria-label="Machines">
      <div className="desktop-machine-selected"><Icon name="check" /><span>{current}</span></div>
      {directory?.instances.filter((instance) => instance.id !== config?.desktopInstanceId).map((instance) => <button type="button"
        key={instance.id} disabled={instance.status !== "active" || loading} onClick={() => choose(() => desktop.selectInstance(instance.id))}>
        <Icon name="computer" /><span>{instance.name}<small>{instance.status === "active" ? instance.host : instance.status}</small></span>
      </button>)}
      {loading && <small role="status">Loading machines…</small>}
      {failed && <button type="button" onClick={() => void load()}>Retry loading machines</button>}
      <div className="desktop-machine-actions">
        <button type="button" onClick={() => choose(desktop.openConsole)}>Sloppy Console</button>
        <button type="button" onClick={() => choose(desktop.chooseServer)}>Connect to another server…</button>
      </div>
    </div>
  </details>;
}
