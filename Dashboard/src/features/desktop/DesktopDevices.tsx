import React, { useRef, useState } from "react";
import { DesktopWorkIcon as Icon } from "../work/DesktopWorkChrome";

type Device = { id: string; name: string; state: string; ready: boolean };

export function DesktopDevices() {
  const [platform, setPlatform] = useState("");
  const [items, setItems] = useState<Device[]>([]);
  const [preview, setPreview] = useState<{ device: Device; frame: string } | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const request = useRef(0);

  async function load(type: string, device?: Device) {
    const current = ++request.current;
    setError("");
    setPlatform(type);
    setBusy(true);
    if (!device) { setItems([]); setPreview(null); }
    try {
      const result = await window.sloppyDesktop?.devices(type, device?.id);
      if (current !== request.current) return;
      if (!result || result.error) throw new Error(result?.error || "Device preview unavailable.");
      if (device && result.preview) setPreview({ device, frame: result.preview });
      else setItems(result.devices || []);
    } catch (reason) {
      if (current === request.current) setError(reason instanceof Error ? reason.message : "Could not load the device list.");
    } finally { if (current === request.current) setBusy(false); }
  }

  return <section className="desktop-device-pane" aria-label="Local devices">
    {preview ? <>
      <header><button type="button" onClick={() => { request.current++; setPreview(null); setBusy(false); setError(""); }}>‹ Devices</button>
        <strong>{preview.device.name}</strong>
        <button type="button" disabled={busy} onClick={() => void load(platform, preview.device)} aria-label="Refresh preview"><Icon name="refresh" /></button>
      </header>
      <img alt={preview.device.name + " preview"} src={preview.frame} />
    </> : <>
      <h2>Devices</h2>
      <p>Preview a local device beside your chat. A frame is captured only when you choose Preview or Refresh.</p>
      <div className="desktop-device-platforms">
        {["iOS", "Android"].map(type => <button key={type} type="button" onClick={() => void load(type)} aria-pressed={type === platform}>
          <Icon name={type === "iOS" ? "phone_iphone" : "android"} />{type}
        </button>)}
      </div>
      <p>iOS requires Xcode on a Mac. For Android, install SDK Platform-Tools and authorize the device in ADB.</p>
      {platform && <header><strong>{platform}</strong><button type="button" aria-label="Refresh devices" disabled={busy}
        onClick={() => void load(platform)}><Icon name="refresh" /></button></header>}
      {platform && !items.length && !busy && !error && <p>No devices found. Start a simulator or connect a device.</p>}
      {items.map(item => <article key={item.id}>
        <div><strong>{item.name}</strong><p>{item.state}</p></div>
        <button type="button" disabled={busy || !item.ready} onClick={() => void load(platform, item)}>Preview</button>
      </article>)}
    </>}
    {busy && <p role="status">Loading…</p>}
    {error && <p role="alert">{error}</p>}
  </section>;
}
