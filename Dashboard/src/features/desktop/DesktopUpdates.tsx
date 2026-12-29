import React, { useEffect, useState } from "react";
import type { UpdateStatus } from "../updates/useUpdateCheck";

type Version = Awaited<ReturnType<NonNullable<Window["sloppyDesktop"]>["version"]>>;

export function DesktopUpdates({ backend, checking, checkBackend, children }: {
  backend: UpdateStatus | null; checking: boolean; checkBackend: () => Promise<void>; children: React.ReactNode;
}) {
  const [version, setVersion] = useState<Version | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [dismissed, setDismissed] = useState(false);
  useEffect(() => {
    void window.sloppyDesktop?.version().then(setVersion).catch(() => setError("Could not read the app version."));
  }, []);
  async function check() {
    setBusy(true);
    setError("");
    try {
      setVersion(await window.sloppyDesktop!.version(true));
      setDismissed(false);
    } catch { setError("Could not check the project’s releases. Check your connection and retry."); }
    finally { setBusy(false); }
  }
  return <>
    <section className="desktop-preferences">
      <p>Sloppy versions and updates.</p>
      <section className="desktop-pref-block">
        <h3>Sloppy Backend</h3>
        <p>Check for updates on the server connected to this client.</p>
        <div className="desktop-pref-row">
          <div>
            <strong>{backend?.updateKind === "git" ? "Running version · Git build" :
              backend?.currentVersion ? "Running version · " + backend.currentVersion : "Version unavailable"}</strong>
            <small>{backend?.updateAvailable ? "Update available" + (backend.latestVersion ? " · " + backend.latestVersion : "") :
              backend?.lastCheckedAt ? "Checked " + new Date(backend.lastCheckedAt).toLocaleString() : "Open details for build information."}</small>
          </div>
          <button type="button" disabled={checking} onClick={() => void checkBackend()}>
            {checking ? "Checking…" : "Check for Backend Updates"}
          </button>
        </div>
      </section>
      <section className="desktop-pref-block">
        <h3>Sloppy Electron</h3>
        <div className="desktop-pref-row">
          <strong>Client version · {version?.current || "…"}</strong>
          <button type="button" disabled={busy || !version} onClick={() => void check()}>{busy ? "Checking…" : "Check for Client Updates"}</button>
        </div>
        {error ? <p role="alert">{error}</p> : version?.available && !dismissed ? <div role="status" className="desktop-update-ready">
          <strong>Sloppy Electron {version.latest} is available.</strong>
          <p>Open the releases page to review and download the client for this machine.</p>
          <div className="desktop-pref-actions">
            <button type="button" onClick={() => setDismissed(true)}>Later</button>
            <button type="button" className="desktop-prominent" onClick={() => window.sloppyDesktop?.openReleases()}>View release</button>
          </div>
        </div> : <p role="status">{version?.latest === null ? "No matching Electron package was found in recent releases." :
          version?.available ? "Update dismissed." : version?.latest ? "Your client is up to date." :
          "Check GitHub Releases for a client build for this platform."}</p>}
      </section>
    </section>
    <details className="desktop-provider-sources">
      <summary>Backend build details, license, and source</summary>{children}
    </details>
  </>;
}
