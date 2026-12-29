import React, { useEffect, useRef, useState } from "react";
import { AggregatedModelPicker } from "./AggregatedModelPicker";
import type { AggregatedModelOption } from "../../agents/utils/aggregateProviderModels";

type Alias = { id: number; name: string; model: string };

function DesktopAliases({ aliases, models, status, onChange }: {
  aliases: Record<string, string>; models: AggregatedModelOption[]; status: string;
  onChange: (aliases: Record<string, string>) => void;
}) {
  const nextId = useRef(0);
  const entries = () => Object.entries({ fast: "", heavy: "", ...aliases })
    .map(([name, model]) => ({ id: ++nextId.current, name, model }));
  const [rows, setRows] = useState<Alias[]>(entries);
  const saved = JSON.stringify(aliases);
  const lastChange = useRef(saved);
  useEffect(() => {
    if (lastChange.current !== saved) {
      setRows(entries());
      lastChange.current = saved;
    }
  }, [saved]);
  function update(items: Alias[]) {
    setRows(items);
    const duplicate = items.some((item, index) => item.name.trim() &&
      items.some((other, n) => n !== index && other.name.trim() === item.name.trim()));
    if (duplicate) return;
    const values = Object.fromEntries(items.filter(item => item.name.trim() && item.model.trim())
      .map(item => [item.name.trim(), item.model.trim()]));
    lastChange.current = JSON.stringify(values);
    if (lastChange.current !== saved) onChange(values);
  }
  function patch(row: Alias, change: Partial<Alias>) {
    update(rows.map(item => item.id === row.id ? { ...item, ...change } : item));
  }
  return <section className="desktop-preferences desktop-aliases">
    <p>Aliases for fast, heavy, and specialized models.</p>
    <h3>Aliases</h3>
    {status && <small role="status">{status}</small>}
    {rows.map(row => {
      const duplicate = row.name.trim() && rows.some(item => item.id !== row.id && item.name.trim() === row.name.trim());
      return <div key={row.id} className="desktop-pref-block">
        <label className="desktop-pref-row">Alias
          <input value={row.name} placeholder="Alias name" aria-invalid={Boolean(duplicate)} onChange={event => patch(row, { name: event.target.value })} />
        </label>
        {duplicate && <p role="alert">Choose a unique alias.</p>}
        <AggregatedModelPicker label="Model" aria-label="Model" value={row.model} aggregatedModels={models}
          allowCustomId onChange={model => patch(row, { model })} />
        <small>Choose a model or enter an ID and press Return. Leave empty to remove the alias.</small>
        <div className="desktop-pref-actions">
          <button type="button" onClick={() => update(rows.filter(item => item.id !== row.id))}>Remove</button>
        </div>
      </div>;
    })}
    <button type="button" onClick={() => update([...rows, { id: ++nextId.current, name: "", model: "" }])}>Add Alias</button>
  </section>;
}

export function ModelRoutingEditor({
  draftConfig,
  mutateDraft,
  modelRoutingCatalog,
  modelRoutingCatalogStatus
}) {
  const routing = draftConfig.modelRouting || {};
  const fast = routing.fast ?? "";
  const heavy = routing.heavy ?? "";
  if (globalThis.window?.__SLOPPY_CONFIG__?.desktopConnectionManaged) {
    return <DesktopAliases aliases={routing} models={modelRoutingCatalog} status={modelRoutingCatalogStatus}
      onChange={aliases => mutateDraft(draft => { draft.modelRouting = aliases; })} />;
  }

  return (
    <section className="entry-editor-card">
      <h3>Model aliases</h3>
      <p className="placeholder-text">
        Optional shortcuts for <code>model:</code> in skill <code>SKILL.md</code> frontmatter and for{" "}
        <code>workers.spawn</code> with <code>skillId</code>. Pick a model from your configured providers (same
        catalog as agent default model). Clear removes the alias.
      </p>
      {modelRoutingCatalogStatus ? (
        <p className="placeholder-text" style={{ marginBottom: 12 }}>
          {modelRoutingCatalogStatus}
        </p>
      ) : null}
      <div className="entry-form-grid" style={{ maxWidth: 640 }}>
        <AggregatedModelPicker
          label={
            <>
              Alias <code>fast</code> → model
            </>
          }
          value={fast}
          onChange={(id) =>
            mutateDraft((draft) => {
              if (!draft.modelRouting) draft.modelRouting = {};
              const v = String(id || "").trim();
              if (!v) {
                delete draft.modelRouting.fast;
              } else {
                draft.modelRouting.fast = v;
              }
            })
          }
          aggregatedModels={modelRoutingCatalog}
        />
        <AggregatedModelPicker
          label={
            <>
              Alias <code>heavy</code> → model
            </>
          }
          value={heavy}
          onChange={(id) =>
            mutateDraft((draft) => {
              if (!draft.modelRouting) draft.modelRouting = {};
              const v = String(id || "").trim();
              if (!v) {
                delete draft.modelRouting.heavy;
              } else {
                draft.modelRouting.heavy = v;
              }
            })
          }
          aggregatedModels={modelRoutingCatalog}
        />
      </div>
      <p className="placeholder-text" style={{ marginTop: 12 }}>
        Advanced: add more keys by editing the JSON in the <strong>Config</strong> raw view — <code>modelRouting</code>{" "}
        is a flat string map.
      </p>
    </section>
  );
}
