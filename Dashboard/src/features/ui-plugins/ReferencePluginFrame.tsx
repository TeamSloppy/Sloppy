import { useLayoutEffect, useRef } from "react";
import type { createUIPluginsClient, UIPluginAssets } from "../../shared/api/uiPlugins";

export const referencePluginId = "team.sloppy.server-status";
export const referencePluginVersion = "0.1.0";
const entry = "web/index.html";
const css = "web/assets/app.css";
const js = "web/assets/app.js";
// Reviewed byte fingerprints for Examples/UIPlugins/ServerStatus/web. Never trust a checksum from the bundle.
const hashes = new Map([
  [entry, "3df04ad098d9d35c6379dd34643f895ded094a3a825d08d23993236a92de5029"],
  [css, "ed50d31b988e89ebe5369529955d353c3f52fad777e2b0342e2fc3fc5d969e0f"],
  [js, "851a6034ae1001080677f68015a029ee8fffe123a4e80d565340d3d97822e0ca"]
]);

type ReferenceDocument = { html: string; key: string };

export async function makeReferencePluginDocument(panel: UIPluginAssets): Promise<ReferenceDocument> {
  const invalid = () => new Error("This package does not match the reviewed Server Status panel. Use Read Core snapshot instead.");
  if (panel.entry !== entry || !Array.isArray(panel.assets) || panel.assets.length !== hashes.size || !crypto.subtle) throw invalid();
  const content = new Map<string, { text: string; integrity: string }>();
  for (const { path, base64 } of panel.assets) {
    if (!hashes.has(path) || content.has(path) || typeof base64 !== "string" || base64.length > 65536) throw invalid();
    const bytes = Uint8Array.from(atob(base64), (char) => char.charCodeAt(0));
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
    const hex = Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join("");
    if (hex !== hashes.get(path)) throw invalid();
    content.set(path, { text: new TextDecoder("utf-8", { fatal: true }).decode(bytes), integrity: `sha256-${btoa(String.fromCharCode(...digest))}` });
  }
  const html = content.get(entry)!.text;
  const style = content.get(css)!;
  const key = Array.from(crypto.getRandomValues(new Uint8Array(16)), (byte) => byte.toString(16).padStart(2, "0")).join("");
  // Replies travel over a new port owned by the requesting document, not a navigable WindowProxy.
  const script = content.get(js)!.text.replace(
    "parent.postMessage({ type: 'sloppy.plugin.request', id, method }, '*');",
    `const channel = new MessageChannel();
    const close = setTimeout(() => channel.port1.close(), 5500);
    channel.port1.onmessage = ({ data }) => {
      clearTimeout(close);
      channel.port1.close();
      window.dispatchEvent(new MessageEvent('message', { source: parent, data: { type: 'sloppy.plugin.theme', tokens: data.tokens } }));
      window.dispatchEvent(new MessageEvent('message', { source: parent, data }));
    };
    parent.postMessage({ type: 'sloppy.plugin.request', id, method, key: '${key}' }, '*', [channel.port2]);`
  );
  const scriptDigest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(script)));
  const scriptIntegrity = `sha256-${btoa(String.fromCharCode(...scriptDigest))}`;
  // Inline only the verified assets. The original deferred script is moved below its DOM.
  const policy = `default-src 'none'; script-src '${scriptIntegrity}'; style-src '${style.integrity}'; base-uri 'none'; form-action 'none'`;
  const documentHTML = html.replace("<head>", `<head><meta http-equiv="Content-Security-Policy" content="${policy}">`)
    .replace('<link rel="stylesheet" href="assets/app.css">', () => `<style>${style.text}</style>`)
    .replace('<script defer src="assets/app.js"></script>', "")
    .replace("</body>", () => `<script>${script}</script></body>`);
  return { html: documentHTML, key };
}

function themeTokens(frame: HTMLIFrameElement) {
  const mapping = { bg: "--surface", fg: "--text", muted: "--muted", border: "--line", accent: "--accent" };
  const style = getComputedStyle(frame);
  const canvas = document.createElement("canvas").getContext("2d");
  if (!canvas) return {};
  return Object.fromEntries(Object.entries(mapping).flatMap(([role, property]) => {
    canvas.fillStyle = "#000000";
    const value = style.getPropertyValue(property).trim();
    if (!value || !CSS.supports("color", value)) return [];
    canvas.fillStyle = value;
    return /^#[0-9a-f]{6}$/i.test(canvas.fillStyle) ? [[role, canvas.fillStyle]] : [];
  }));
}

export function ReferencePluginFrame({ pluginDocument, api, onNavigation }: {
  pluginDocument: ReferenceDocument;
  api: ReturnType<typeof createUIPluginsClient>;
  onNavigation: () => void;
}) {
  const frame = useRef<HTMLIFrameElement>(null);
  const loads = useRef(0);
  const navigated = useRef(false);

  useLayoutEffect(() => {
    const element = frame.current;
    if (!element) return;
    const controller = new AbortController();
    let pending = false;
    function onMessage({ source, origin, data, ports }: MessageEvent) {
      if (navigated.current || !source || source !== element.contentWindow || origin !== "null" || !data
        || data.type !== "sloppy.plugin.request") return;
      if (data.key !== pluginDocument.key || ports.length !== 1 || typeof data.id !== "string" || !/^[0-9a-f]{32}$/.test(data.id)
        || (data.method !== "health.get" && data.method !== "health.refresh") || pending) {
        ports.forEach((port) => port.close());
        return;
      }
      pending = true;
      const { id } = data;
      const port = ports[0];
      const reply = (payload: object) => {
        if (!controller.signal.aborted && !navigated.current && source === element.contentWindow) {
          port.postMessage({ type: "sloppy.plugin.response", id, tokens: themeTokens(element), ...payload });
        }
      };
      const call = data.method === "health.get" ? api.health : api.refresh;
      void call(referencePluginId, controller.signal).then(({ stale, snapshot }) => {
        reply({ result: { stale, snapshot: snapshot && { status: snapshot.status, version: snapshot.version, updatedAt: snapshot.updatedAt } } });
      }, () => reply({ error: "health_unavailable" })).finally(() => { port.close(); pending = false; });
    }
    window.addEventListener("message", onMessage);
    return () => { controller.abort(); window.removeEventListener("message", onMessage); };
  }, [api, pluginDocument.key]);

  return <iframe ref={frame} title="Server Status web panel" className="ui-plugin-reference-frame"
    sandbox="allow-scripts" referrerPolicy="no-referrer" srcDoc={pluginDocument.html} onLoad={() => {
      if (++loads.current > 1) {
        navigated.current = true;
        onNavigation();
        return;
      }
    }} />;
}
