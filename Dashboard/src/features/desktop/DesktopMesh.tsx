import React, { useEffect, useState } from "react";
import type { CoreApi } from "../../shared/api/coreApi";
import { NodesView } from "../../views/NodesView";
import { desktopRequest, useDesktopData } from "./desktopData";

type Node = { id: string; name?: string; displayName?: string; endpoint?: string; status: string };
const targetKey = "sloppy.mesh.default.v1";
const loadNodes = () => desktopRequest<Node[]>("/v1/node/mesh/nodes");
function initialTarget() {
  try { return localStorage.getItem(targetKey) || ""; } catch { return ""; }
}

export function DesktopMesh({ api }: { api: CoreApi }) {
  const { data, busy, error, refresh } = useDesktopData(loadNodes);
  const [selected, setSelected] = useState(initialTarget);
  const [invite, setInvite] = useState("");
  const [connecting, setConnecting] = useState(false);
  const [problem, setProblem] = useState("");
  const [advanced, setAdvanced] = useState(false);
  const target = data?.some(node => node.id === selected) ? selected : data?.[0]?.id || "";
  useEffect(() => {
    if (!target) return;
    try { localStorage.setItem(targetKey, target); } catch { /* The current session still has a target. */ }
  }, [target]);

  async function connect() {
    if (connecting || !invite.trim()) return;
    setConnecting(true);
    setProblem("");
    try {
      const result = await api.acceptMeshInvite({ token: invite.trim() });
      if (!result?.id) throw new Error("The server did not return a mesh node.");
      setSelected(String(result.id));
      setInvite("");
      await refresh();
    } catch { setProblem("Could not join this mesh. Check the invitation and try again."); }
    finally { setConnecting(false); }
  }
  if (advanced) return <>
    <div className="desktop-preferences">
      <button type="button" onClick={() => { setAdvanced(false); void refresh(); }}>← Back to Mesh</button>
    </div>
    <NodesView coreApi={api} defaultNodeId={target} />
  </>;
  return <section className="desktop-preferences desktop-mesh">
    <h2>Mesh</h2>
    <p>Connect your machines and choose where to work.</p>
    <form className="desktop-pref-block" onSubmit={event => { event.preventDefault(); void connect(); }}>
      <h3>Join a mesh</h3>
      <label className="desktop-pref-row">
        Invite token
        <input type="password" autoComplete="off" placeholder="slp_mesh_…" value={invite}
          onChange={event => { setInvite(event.target.value); setProblem(""); }} disabled={connecting} />
      </label>
      <div className="desktop-pref-row">
        <small>Paste an invite beginning with slp_mesh_.</small>
        <button type="submit" className="desktop-prominent" disabled={connecting || !invite.trim()}>
          <span className="material-symbols-rounded" aria-hidden="true">link</span> {connecting ? "Connecting…" : "Connect"}
        </button>
      </div>
      {problem && <p role="alert">{problem}</p>}
    </form>
    <section className="desktop-pref-block">
      <h3>Connected nodes</h3>
      <div className="desktop-pref-row">
        <small>Choose the default node for this client.</small>
        <button type="button" onClick={refresh} disabled={busy}>
          <span className="material-symbols-rounded" aria-hidden="true">refresh</span> Refresh
        </button>
      </div>
      {busy && <p role="status">Loading nodes…</p>}
      {error && <p role="alert">{error}</p>}
      {!busy && !error && !data?.length && <div className="desktop-usage-empty">
        <span className="material-symbols-rounded" aria-hidden="true">hub</span>
        <h3>No connected nodes</h3>
        <p>Use an invite above, or refresh to discover nodes.</p>
      </div>}
      {data?.map(node => <button type="button" className="desktop-mesh-node" key={node.id}
        aria-pressed={node.id === target} onClick={() => setSelected(node.id)}>
        <span className="material-symbols-rounded" aria-hidden="true">computer</span>
        <span>{node.displayName || node.name || node.id}<small>{[node.status, node.endpoint].filter(Boolean).join(" · ")}</small></span>
        {target === node.id && <span>✓ Default</span>}
      </button>)}
    </section>
    <button type="button" onClick={() => setAdvanced(true)}>Manage mesh and invitations…</button>
  </section>;
}
