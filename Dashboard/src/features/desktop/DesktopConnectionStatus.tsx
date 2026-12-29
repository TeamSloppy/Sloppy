import React, { useEffect, useId, useRef, useState } from "react";
import { buildApiURL, resolveApiBase } from "../../shared/api/httpClient";
import { connectionTrafficSnapshot } from "../../shared/api/requestPerformance";

type Health = {
  state: "Connected" | "Connecting" | "Offline";
  checked?: Date;
  latency?: number;
  failedRequestId?: string;
};

function formatBytes(bytes: number) {
  const units = ["byte", "kilobyte", "megabyte", "gigabyte", "terabyte"] as const;
  const index = Math.min(units.length - 1, bytes ? Math.floor(Math.log10(bytes) / 3) : 0);
  return new Intl.NumberFormat(undefined, { style: "unit", unit: units[index], unitDisplay: index ? "short" : "long", maximumFractionDigits: 1 })
    .format(bytes / 1000 ** index);
}

export function DesktopConnectionStatus() {
  const id = useId();
  const root = useRef<HTMLDivElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  const [hovering, setHovering] = useState(false);
  const [pinned, setPinned] = useState(false);
  const [health, setHealth] = useState<Health>({ state: "Connecting" });
  const [traffic, setTraffic] = useState(connectionTrafficSnapshot);
  const open = pinned || hovering;
  const relay = window.__SLOPPY_CONFIG__?.desktopRelay;
  const server = window.__SLOPPY_CONFIG__?.desktopInstance || new URL(resolveApiBase()).host;

  useEffect(() => {
    const lifetime = new AbortController();
    let timer: number;
    let failures = 0;
    async function check() {
      const start = performance.now();
      let failedRequestId: string | null | undefined;
      let reachable = false;
      try {
        const response = await fetch(buildApiURL("/health"), {
          cache: "no-store", redirect: "error", signal: AbortSignal.any([lifetime.signal, AbortSignal.timeout(6000)])
        });
        failedRequestId = response.headers.get("x-sloppy-request-id");
        reachable = response.ok && (await response.json())?.status === "ok";
      } catch { /* Missing or invalid health response. */ }
      if (lifetime.signal.aborted) return;
      failures = reachable ? 0 : failures + 1;
      const checked = new Date();
      const latency = Math.round(performance.now() - start);
      setHealth((previous) => reachable ? { ...previous, state: "Connected", checked, latency } : {
        ...previous, state: failures === 1 ? "Connecting" : "Offline", checked,
        failedRequestId: failedRequestId || previous.failedRequestId
      });
      timer = window.setTimeout(check, reachable ? 5000 : 2000);
    }
    void check();
    return () => { lifetime.abort(); window.clearTimeout(timer); };
  }, []);

  useEffect(() => {
    if (!open) return;
    const update = () => setTraffic(connectionTrafficSnapshot());
    const close = () => { setPinned(false); setHovering(false); };
    const outside = (event: PointerEvent) => { if (!root.current?.contains(event.target as Node)) close(); };
    const escape = (event: KeyboardEvent) => {
      if (event.key !== "Escape" || (!pinned && !root.current?.contains(document.activeElement))) return;
      close();
      if (root.current?.contains(document.activeElement)) trigger.current?.focus();
    };
    update();
    const timer = window.setInterval(update, 1000);
    document.addEventListener("pointerdown", outside);
    document.addEventListener("keydown", escape);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener("pointerdown", outside);
      document.removeEventListener("keydown", escape);
    };
  }, [open, pinned]);

  const dot = <span className="desktop-connection-dot" data-state={health.state.toLowerCase()} aria-hidden="true" />;
  return <div ref={root} className="desktop-connection-status"
    onPointerEnter={() => setHovering(true)} onPointerLeave={() => setHovering(false)}>
    <button ref={trigger} type="button" className="desktop-connection-trigger"
      aria-label={`Server connection: ${health.state}`} aria-expanded={open} aria-controls={open ? id : undefined}
      onClick={() => { if (pinned) setHovering(false); setPinned(!pinned); }}>
      {dot}<span className="desktop-connection-label">{health.state}</span>
    </button>
    {open && <div id={id} className="desktop-connection-popover">
      <strong>{dot}{health.state}</strong>
      <dl>
        <dt>Server</dt><dd>{server}</dd>
        <dt>Transport</dt><dd>{relay ? "Managed relay" : "Direct"}</dd>
        <dt>Open event streams</dt><dd>{traffic.openStreams}</dd>
        <dt>Active API requests</dt><dd>{traffic.active}</dd>
        <dt>Sent payload</dt><dd>{formatBytes(traffic.sentBytes)}</dd>
        <dt>Received payload</dt><dd>{formatBytes(traffic.receivedBytes)}</dd>
        {health.latency != null && <><dt>Health check latency</dt><dd>{health.latency} ms</dd></>}
        {health.checked && <><dt>Last checked</dt><dd>{health.checked.toLocaleTimeString()}</dd></>}
        {health.failedRequestId && <><dt className="desktop-connection-id">Last failed check ID</dt>
          <dd className="desktop-connection-id"><code>{health.failedRequestId}</code></dd></>}
      </dl>
    </div>}
  </div>;
}
