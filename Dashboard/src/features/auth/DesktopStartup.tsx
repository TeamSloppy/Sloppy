import React, { useEffect, useState } from "react";
import { resolveApiBase } from "../../shared/api/httpClient";

export function DesktopStartup({ failed, retry }: { failed: boolean; retry: () => void }) {
  const instance = window.__SLOPPY_CONFIG__?.desktopInstance;
  const [delayed, setDelayed] = useState(false);
  useEffect(() => {
    setDelayed(false);
    const timer = window.setTimeout(() => setDelayed(true), 5000);
    return () => window.clearTimeout(timer);
  }, [failed]);

  return <main className="desktop-auth-screen desktop-startup">
    <section>
      <strong className="desktop-wordmark">sloppy.</strong>
      {failed ? <div role="alert">
        <h1>Couldn’t open this workspace</h1>
        <p>Check that {instance || new URL(resolveApiBase()).host} is online and you have access.</p>
      </div> : <div role="status">
        <span className="desktop-opening-spinner" aria-hidden="true" />
        <p>Opening Sloppy…</p>
      </div>}
      {(failed || delayed) && <div className="desktop-startup-actions">
        <button type="button" onClick={instance ? window.sloppyDesktop?.openConsole : window.sloppyDesktop?.chooseServer}>Choose another server</button>
        {failed && <button type="button" onClick={retry}>Retry</button>}
      </div>}
    </section>
  </main>;
}
