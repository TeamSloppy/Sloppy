import React, { useEffect, useId, useLayoutEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { filterModelsByQuery } from "../agents/utils/aggregateProviderModels";
import { groupModelsForPicker } from "../agents/utils/modelPickerSections";

type Model = { id: string; title?: string; capabilities?: string[] };
import { DesktopWorkIcon as Icon } from "./DesktopWorkChrome";

export function DesktopModelPicker({ models, selected, disabled, reasoning, efforts, agentPicker,
  onSelectModel, onSelectEffort, onRefresh, onEditModels }: {
  models: Model[];
  selected: string;
  disabled: boolean;
  reasoning: string;
  efforts: { id: string; label: string }[];
  agentPicker?: React.ReactNode;
  onSelectModel: (id: string) => void;
  onSelectEffort: (id: string) => void;
  onRefresh: () => Promise<void>;
  onEditModels?: () => void;
}) {
  const id = useId();
  const trigger = useRef<HTMLButtonElement>(null);
  const panel = useRef<HTMLDivElement>(null);
  const search = useRef<HTMLInputElement>(null);
  const [view, setView] = useState<"effort" | "models" | null>(null);
  const [query, setQuery] = useState("");
  const [refresh, setRefresh] = useState(0);
  const [loading, setLoading] = useState(false);
  const [refreshError, setRefreshError] = useState(false);
  const [position, setPosition] = useState<React.CSSProperties>();
  const selectedModel = models.find((model) => model.id === selected);
  const title = selectedModel?.title || selected || "Model";
  const supportsEffort = selectedModel?.capabilities?.some((capability) => capability.toLowerCase() === "reasoning");
  const index = Math.max(0, efforts.findIndex((option) => option.id === reasoning));
  const effortTitle = efforts[index].id === "default" ? "Default" : efforts[index].label;
  const groups = view === "models" ? groupModelsForPicker(filterModelsByQuery(models, query), selected) : [];

  function close() {
    setView(null);
    trigger.current?.focus();
  }

  useLayoutEffect(() => {
    const anchor = trigger.current;
    if (!view || !anchor) return;
    const update = () => {
      const bounds = anchor.getBoundingClientRect();
      const center = bounds.left + bounds.width / 2;
      const width = Math.min(view === "models" ? 440 : 360, window.innerWidth - 24);
      const left = Math.max(12, Math.min(center - width / 2, window.innerWidth - width - 12));
      setPosition({ left, width, bottom: window.innerHeight - bounds.top + 10,
        maxHeight: bounds.top - 20, "--model-pointer": `${Math.max(18, Math.min(width - 18, center - left))}px` } as React.CSSProperties);
    };
    const observer = new ResizeObserver(update);
    observer.observe(anchor);
    const form = anchor.closest("form");
    if (form) observer.observe(form);
    update();
    window.addEventListener("resize", update);
    return () => { observer.disconnect(); window.removeEventListener("resize", update); };
  }, [view]);

  useEffect(() => {
    if (!view) return;
    if (view === "models") search.current?.focus();
    else panel.current?.querySelector("button")?.focus();
    const dismiss = (event: PointerEvent) => {
      if (!panel.current?.contains(event.target as Node) && !trigger.current?.contains(event.target as Node)) setView(null);
    };
    document.addEventListener("pointerdown", dismiss);
    return () => document.removeEventListener("pointerdown", dismiss);
  }, [view]);

  useEffect(() => {
    if (view !== "models") return;
    let active = true;
    setLoading(true);
    setRefreshError(false);
    onRefresh().catch(() => { if (active) setRefreshError(true); })
      .finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, [view, refresh, onRefresh]);

  function openModels() { setQuery(""); setView("models"); }

  return <>
    <button ref={trigger} type="button" className="desktop-model-trigger" aria-haspopup="dialog"
      aria-controls={view ? id : undefined} aria-expanded={view != null} disabled={disabled}
      aria-label={`Select chat model, ${title}${supportsEffort ? `, reasoning ${effortTitle}` : ""}`} title={title}
      onClick={() => {
        if (view) close();
        else if (supportsEffort) setView("effort");
        else openModels();
      }}>
      <span>{title}</span>{supportsEffort && <small>· {effortTitle}</small>}<Icon name="expand_more" />
    </button>
    {view && createPortal(<div ref={panel} id={id} role="dialog" aria-label={view === "models" ? "Select model" : "Model and reasoning"}
      className={`desktop-model-popover ${view}`} data-effort={efforts[index].id} style={position} onKeyDown={(event) => {
        if (event.key === "Escape" && !event.defaultPrevented) {
          event.preventDefault();
          event.stopPropagation();
          close();
        }
      }}>
      {view === "effort" ? <>
        <div className="desktop-model-effort-header">
          <button type="button" aria-label={`Select model, current model ${title}`} onClick={openModels}>
            <strong>{effortTitle}<Icon name="chevron_right" /></strong><span>{title}</span>
          </button>
          <button type="button" className="desktop-model-reset" title="Reset effort to Default" aria-label="Reset effort to Default"
            disabled={index === 0 || disabled} onClick={() => onSelectEffort(efforts[0].id)}><Icon name="replay" /></button>
        </div>
        <div className="desktop-model-effort-scale" style={{ "--effort-count": efforts.length,
          "--effort-fill": index === efforts.length - 1 ? "100%" : `calc(${(index + 0.5) * 100 / efforts.length}% + 20px)` } as React.CSSProperties}>
          <div className="desktop-effort-dots" aria-hidden="true">{efforts.map((option, dot) => <span key={option.id} data-selected={dot === index} />)}</div>
          <input type="range" aria-label="Reasoning effort" aria-valuetext={effortTitle} min={0} max={efforts.length - 1} step={1}
            disabled={disabled} value={index} onChange={(event) => onSelectEffort(efforts[Number(event.target.value)].id)} />
        </div>
        {agentPicker && <div className="desktop-model-agent"><Icon name="person" />{agentPicker}</div>}
      </> : <>
        <header><button type="button" aria-label={supportsEffort ? "Back to reasoning" : "Close model picker"}
          onClick={() => supportsEffort ? setView("effort") : close()}><Icon name={supportsEffort ? "chevron_left" : "close"} /></button><strong>Select model</strong></header>
        <label className="desktop-model-search"><Icon name="search" /><input ref={search} className="actor-team-search"
          aria-label="Search models" placeholder="Search models" value={query} onChange={(event) => setQuery(event.target.value)}
          onKeyDown={(event) => { if (event.key === "Enter") event.preventDefault(); }} /></label>
        {loading && <div className="desktop-model-feedback" role="status">Loading models…</div>}
        {refreshError && <div className="desktop-model-feedback" role="alert">Couldn’t load models.</div>}
        <div className="desktop-model-list">
          {groups.map((group) => <section key={group.title}><h3>{group.title}</h3>{group.models.map((model) => <button
            key={model.id} type="button" aria-pressed={model.id === selected} disabled={disabled} onClick={() => {
              onSelectModel(model.id);
              if (model.capabilities?.some((capability) => capability.toLowerCase() === "reasoning")) setView("effort");
              else close();
            }}><span>{model.title || model.id}</span>{model.id === selected && <Icon name="check" />}</button>)}</section>)}
          {!groups.length && !loading && !refreshError && <div className="desktop-model-feedback">{models.length ? "No matching models" : "No models available"}</div>}
        </div>
        <footer><button type="button" disabled={loading} onClick={() => setRefresh((value) => value + 1)}><Icon name="refresh" />Refresh</button>
          {onEditModels && <button type="button" onClick={() => { close(); onEditModels(); }}><Icon name="settings" />Edit Models…</button>}</footer>
      </>}
    </div>, document.body)}
  </>;
}
