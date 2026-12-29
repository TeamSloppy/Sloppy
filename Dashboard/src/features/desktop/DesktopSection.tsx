import React from "react";
import { DesktopWorkIcon as Icon } from "../work/DesktopWorkChrome";
import "./desktopSections.css";

export function DesktopSection({ title, children, actions, busy, error, refresh, subtitle, heading }: {
  title: string;
  children: React.ReactNode;
  actions?: React.ReactNode;
  busy: boolean;
  error: string;
  refresh: () => void;
  subtitle?: string;
  heading?: string;
}) {
  return <section className="desktop-section" aria-label={title} aria-busy={busy}>
    <header>
      <div>
        <h1>{heading || title}</h1>
        {subtitle && <p>{subtitle}</p>}
      </div>
      {actions}
      <button type="button" className="desktop-refresh" onClick={refresh} disabled={busy} aria-label={`Refresh ${title}`}>
        <Icon name="refresh" />
      </button>
    </header>
    {error && <p role="alert">{error} <button type="button" disabled={busy} onClick={refresh}>Retry</button></p>}
    {children}
  </section>;
}

export function DesktopEmpty({ icon, title, children }: { icon: string; title: string; children?: React.ReactNode }) {
  return <div className="desktop-section-empty" role="status">
    <Icon name={icon} />
    <h2>{title}</h2>
    {children && <p>{children}</p>}
  </div>;
}

export function DesktopFilter({ label, options, value, onChange, counts }: {
  label: string;
  options: string[];
  value: string;
  onChange: (choice: string) => void;
  counts?: number[];
}) {
  return <div className="desktop-filter" role="group" aria-label={label}>
    {options.map((item, index) => <button key={item} type="button" aria-pressed={value === item} onClick={() => onChange(item)}>
      {item}{counts && <span aria-hidden="true"> {counts[index]}</span>}
    </button>)}
  </div>;
}
