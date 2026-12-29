import React, { useEffect, useLayoutEffect, useRef, useState } from "react";
import { DesktopWorkIcon as Icon } from "./DesktopWorkChrome";

type BrowserAction = "open" | "back" | "forward" | "reload" | "close";
type RecentSite = { url: string; title: string };
const recentKey = "sloppy.desktop.workspace-browser.recent";
const overlays = 'dialog[open], [role="dialog"], .desktop-model-popover, .desktop-launch-card';

function readRecent(): RecentSite[] {
  try {
    const stored = JSON.parse(localStorage.getItem(recentKey) || "[]");
    return Array.isArray(stored) ? stored.filter((entry) => typeof entry?.title === "string" && /^https?:\/\//i.test(entry?.url)) : [];
  } catch { return []; }
}

function remember(site: RecentSite) {
  const recent = [site, ...readRecent().filter((entry) => entry.url !== site.url)].slice(0, 25);
  try { localStorage.setItem(recentKey, JSON.stringify(recent)); } catch { /* History is optional. */ }
  return recent;
}

export function WorkspaceBrowser({ id, active, initialURL, tools, onTitle, onNewTab, onClose }: {
  id: string;
  active: boolean;
  initialURL?: string;
  tools: React.ReactNode;
  onTitle: (id: string, title: string) => void;
  onNewTab: (url: string) => void;
  onClose: () => void;
}) {
  const desktop = window.sloppyDesktop;
  const [address, setAddress] = useState(initialURL || "");
  const [loaded, setLoaded] = useState(Boolean(initialURL));
  const [navigation, setNavigation] = useState({ url: "", error: "", back: false, forward: false, loading: false });
  const [recent, setRecent] = useState(readRecent);
  const field = useRef<HTMLInputElement>(null);
  const page = useRef<HTMLDivElement>(null);
  const opened = useRef(false);
  const callbacks = useRef({ onNewTab, onClose, onTitle });
  callbacks.current = { onNewTab, onClose, onTitle };

  async function act(action: BrowserAction, input?: string) {
    if (!desktop) return;
    try {
      const { error } = await desktop.workspaceBrowserAction(id, action, input);
      if (error) setNavigation((previous) => ({ ...previous, error }));
      else if (action === "open") setLoaded(true);
    } catch { setNavigation((previous) => ({ ...previous, error: "Could not open the browser tab." })); }
  }

  useEffect(() => desktop?.onWorkspaceBrowserEvent((event) => {
    if (event.id !== id) return;
    if (event.type === "open") callbacks.current.onNewTab(event.url);
    else if (event.type === "close") callbacks.current.onClose();
    else {
      setNavigation(event);
      if (event.url) {
        if (document.activeElement !== field.current) setAddress(event.url);
        callbacks.current.onTitle(id, event.title || new URL(event.url).hostname);
        if (!event.loading && !event.error && /^https?:\/\//i.test(event.url)) {
          setRecent(remember({ url: event.url, title: event.title || new URL(event.url).hostname }));
        }
      }
    }
  }), [desktop, id]);

  useEffect(() => {
    if (initialURL && !opened.current) { opened.current = true; void act("open", initialURL); }
  }, [initialURL]);

  useLayoutEffect(() => {
    if (!desktop || !active) return;
    function hideView() { desktop!.workspaceBrowserLayout(null, null); }
    if (!loaded || navigation.error || !page.current) { hideView(); return; }
    let frame = 0;
    let last = "";
    const element = page.current;
    function measure() {
      frame = 0;
      const box = element.getBoundingClientRect();
      const obstructed = [...document.querySelectorAll(overlays)].some((overlay) => {
        const bounds = overlay.getBoundingClientRect();
        return overlay instanceof HTMLDialogElement && overlay.open ||
          (bounds.width > 0 && bounds.height > 0 && bounds.left < box.right && bounds.right > box.left &&
            bounds.top < box.bottom && bounds.bottom > box.top);
      }) || [...document.querySelectorAll('.desktop-dock-menu[open], .desktop-work-tools[open], .notif-dropdown')]
        .some((menu) => menu.getClientRects().length > 0);
      const bounds = obstructed || document.hidden || !box.width || !box.height ? null
        : { x: box.x, y: box.y, width: box.width, height: box.height };
      const key = JSON.stringify(bounds);
      if (key !== last) { last = key; desktop!.workspaceBrowserLayout(bounds ? id : null, bounds); }
    }
    const schedule = () => { if (!frame) frame = requestAnimationFrame(measure); };
    const resize = new ResizeObserver(schedule);
    resize.observe(element);
    const mutations = new MutationObserver(schedule);
    mutations.observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ["open", "hidden", "class"] });
    window.addEventListener("resize", schedule);
    window.addEventListener("scroll", schedule, true);
    document.addEventListener("visibilitychange", schedule);
    schedule();
    return () => {
      cancelAnimationFrame(frame);
      resize.disconnect();
      mutations.disconnect();
      window.removeEventListener("resize", schedule);
      window.removeEventListener("scroll", schedule, true);
      document.removeEventListener("visibilitychange", schedule);
      hideView();
    };
  }, [active, desktop, id, loaded, navigation.error]);

  return <section className="workspace-browser" aria-label="Workspace browser">
    <div className="workspace-browser-bar">
      <button type="button" aria-label="Back" disabled={!navigation.back} onClick={() => void act("back")}><Icon name="arrow_back" /></button>
      <button type="button" aria-label="Forward" disabled={!navigation.forward} onClick={() => void act("forward")}><Icon name="arrow_forward" /></button>
      <button type="button" aria-label="Reload" disabled={!loaded} onClick={() => void act("reload")}><Icon name="refresh" /></button>
      <form onSubmit={(event) => { event.preventDefault(); if (address.trim()) void act("open", address); }}>
        <input ref={field} value={address} onChange={(event) => setAddress(event.target.value)}
          placeholder="Search or enter address" aria-label="Search or enter address" autoComplete="off" />
        <button type="submit" disabled={!address.trim()} aria-label="Go to address"><Icon name="arrow_outward" /></button>
      </form>
    </div>
    {loaded ? <div ref={page} className="workspace-browser-page">
      {navigation.error ? <p role="alert">{navigation.error}</p> : navigation.loading ? <p role="status">Loading…</p> : null}
    </div> : <div className="workspace-browser-start">
      {navigation.error && <p role="alert">{navigation.error}</p>}
      <section><h2>Tools</h2><div className="workspace-browser-tools">{tools}</div></section>
      <section><h2>Browse</h2><button type="button" onClick={() => field.current?.focus()}><Icon name="language" />Search or open a website</button></section>
      {recent.length > 0 && <section><h2>Recent sites</h2>{recent.slice(0, 8).map((site) => <button key={site.url} type="button" onClick={() => {
        setAddress(site.url);
        void act("open", site.url);
      }}><Icon name="language" /><span>{site.title}<small>{site.url}</small></span></button>)}</section>}
    </div>}
  </section>;
}
