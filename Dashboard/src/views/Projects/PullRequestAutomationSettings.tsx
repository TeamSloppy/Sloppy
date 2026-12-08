import React, { useEffect, useId, useRef, useState } from "react";
import { fetchAgents, fetchGitHubAuthStatus } from "../../api";
import { agentSessionPath } from "../../app/routing/navigateToSessionScreen";
import { WorkPicker } from "../../features/work/WorkPicker";
import {
  fetchPullRequestAutomation,
  savePullRequestAutomation,
  type PullRequestAutomationEvent,
  type PullRequestAutomationSettings as Settings,
  type PullRequestAutomationStatus
} from "../../shared/api/coreApi";
import "./pullRequestAutomation.css";

const REVIEW_INSTRUCTIONS_LIMIT = 4000;

const TRIGGERS: { id: PullRequestAutomationEvent; label: string; description: string; githubOnly?: boolean }[] = [
  { id: "review_requested", label: "Review requests", description: "Review a PR when someone asks for my review." },
  { id: "authored_ready", label: "My ready-to-review PRs", description: "Review my PRs when they open ready for review or leave draft.", githubOnly: true },
  { id: "feedback_received", label: "Feedback on my PRs", description: "Evaluate new comments or reviews on my PRs." }
];

type Field = "source" | "account" | "agent" | "repository" | "interval" | "scope" | "triggers";

type Props = {
  projectId: string;
  repositorySlug?: string;
  provider?: { displayName: string; capabilities?: string[] };
  hasRepository: boolean;
};

export function PullRequestAutomationSettings({ projectId, repositorySlug, provider, hasRepository }: Props) {
  const [status, setStatus] = useState<PullRequestAutomationStatus | null>(null);
  const [settings, setSettings] = useState<Settings | null>(null);
  const [agents, setAgents] = useState<{ id: string; label: string }[]>([]);
  const [source, setSource] = useState<"github" | "provider" | null>(null);
  const [reviewScope, setReviewScope] = useState("");
  const [interval, setIntervalValue] = useState("60");
  const [reload, setReload] = useState(0);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [error, setError] = useState("");
  const [submitted, setSubmitted] = useState(false);
  const errorSummary = useRef<HTMLDivElement>(null);
  const id = useId();
  const fieldId = (field: Field) => `${id}-${field}`;
  const providerSupported = hasRepository && Boolean(provider?.capabilities?.includes("pull_request_events") &&
    provider.capabilities.includes("pull_request_context"));
  const github = (source ?? (providerSupported ? "provider" : "github")) === "github";
  const kinds = settings?.kinds.filter((kind) => github || kind !== "authored_ready") ?? [];
  const reviewIDs = Array.from(new Set(reviewScope.split(/[\s,]+/).filter(Boolean)));
  const account = settings?.account.trim() ?? "";
  const repo = settings?.githubRepository?.trim() ?? "";
  const intervalSeconds = github ? settings?.intervalSeconds ?? 60 : Number(interval);
  const validation: Partial<Record<Field, string>> = {};
  if (!github && settings?.enabled && !providerSupported) validation.source = "Choose a source control provider with PR automation support.";
  if (!account) validation.account = "Enter the account username.";
  if (settings?.enabled && !settings.agentId) validation.agent = "Select a review agent.";
  if (github && !/^[\w.-]+\/[\w.-]+$/.test(repo)) validation.repository = "Use the format owner/repository.";
  if (!Number.isInteger(intervalSeconds) || intervalSeconds < 30 || intervalSeconds > 3600) validation.interval = "Enter 30 to 3600 seconds.";
  if (reviewIDs.length > 100) validation.scope = "Enter at most 100 PR IDs.";
  else if (github && reviewIDs.some((reviewID) => !/^[1-9]\d*$/.test(reviewID))) validation.scope = "Enter PR numbers separated by commas or spaces.";
  if (!kinds.length) validation.triggers = "Choose at least one trigger.";

  function invalid(field: Field) {
    return submitted && validation[field] ? true : undefined;
  }

  function fieldError(field: Field) {
    return invalid(field) && <small id={`${fieldId(field)}-error`} className="pr-automation-field-error">{validation[field]}</small>;
  }

  function invalidProps(field: Field) {
    return { "aria-invalid": invalid(field), "aria-describedby": invalid(field) ? `${fieldId(field)}-error` : undefined };
  }

  function focusErrorSummary() {
    requestAnimationFrame(() => errorSummary.current?.focus());
  }

  useEffect(() => {
    const controller = new AbortController();
    Promise.all([
      fetchPullRequestAutomation(projectId, controller.signal),
      fetchAgents({ includeSystem: false }),
      fetchGitHubAuthStatus()
    ]).then(([current, availableAgents, githubAccount]) => {
      if (controller.signal.aborted) return;
      if (!availableAgents) throw new Error("Could not load agents for this project.");
      const options = availableAgents.flatMap((agent) => typeof agent.id === "string" && typeof agent.displayName === "string"
        ? [{ id: agent.id, label: agent.displayName }] : []);
      setAgents(options);
      const defaults: Settings = {
        enabled: false,
        agentId: options.length === 1 ? options[0].id : "",
        account: typeof githubAccount?.username === "string" ? githubAccount.username : "",
        kinds: ["review_requested", "feedback_received"],
        reviewIDs: [],
        intervalSeconds: 60,
        githubRepository: repositorySlug ?? ""
      };
      setSettings(current?.settings ?? defaults);
      setSource(current ? (current.settings.githubRepository ? "github" : "provider") : null);
      setReviewScope(current?.settings.reviewIDs.join(", ") ?? "");
      setIntervalValue(String(current?.settings.intervalSeconds ?? 60));
      setStatus(current);
    }).catch((failure: Error) => {
      if (!controller.signal.aborted) setError(failure.message);
    });
    return () => controller.abort();
  }, [projectId, reload, repositorySlug]);

  const active = status?.settings.enabled;
  useEffect(() => {
    if (!active || busy) return;
    const controller = new AbortController();
    const timer = window.setInterval(() => {
      fetchPullRequestAutomation(projectId, controller.signal).then((next) => {
        if (!controller.signal.aborted) setStatus(next);
      }).catch(() => {
        // Keep the last known status while Core reconnects.
      });
    }, 15_000);
    return () => { controller.abort(); window.clearInterval(timer); };
  }, [active, busy, projectId]);

  function update(patch: Partial<Settings>) {
    setSettings((current) => current && { ...current, ...patch });
    setMessage("");
    setError("");
  }

  async function save(event: React.FormEvent) {
    event.preventDefault();
    if (!settings || busy) return;
    setSubmitted(true);
    setMessage("");
    setError("");
    if (Object.keys(validation).length) {
      focusErrorSummary();
      return;
    }
    const payload: Settings = {
      ...settings, account, kinds, reviewIDs, intervalSeconds,
      reviewInstructions: settings.reviewInstructions?.trim() ?? "",
      githubRepository: github ? repo : undefined,
      reviewNewGitHubPullRequests: github && kinds.includes("review_requested") ? settings.reviewNewGitHubPullRequests : undefined
    };
    setBusy(true);
    try {
      const next = await savePullRequestAutomation(projectId, payload);
      setSettings({ ...next.settings, githubRepository: next.settings.githubRepository ?? settings.githubRepository });
      setSource(github ? "github" : "provider");
      setReviewScope(next.settings.reviewIDs.join(", "));
      setIntervalValue(String(next.settings.intervalSeconds));
      setStatus(next);
      setSubmitted(false);
      setMessage("Settings saved.");
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : "Could not save auto-review settings.");
      focusErrorSummary();
    } finally {
      setBusy(false);
    }
  }

  const invalidFields = submitted ? Object.entries(validation) : [];
  return (
    <section className="entry-editor-card pr-automation-settings" aria-labelledby={`${id}-title`}>
      <header className="entry-editor-head pr-automation-header">
        <h3 id={`${id}-title`}>PR Auto-review</h3>
        {settings && <div className="pr-automation-status" aria-label="Auto-review status">
          <div role="status" aria-atomic="true" className="pr-automation-status-line">
            <strong><span className="material-symbols-rounded" aria-hidden="true">{active ? "check_circle" : "pause_circle"}</span>
              {active ? "Enabled" : "Disabled"}</strong>
            {active && <span>{status?.pendingEvents ?? 0} pending</span>}
          </div>
          {status?.lastPollAt && <p>Last checked {new Date(status.lastPollAt).toLocaleString()}</p>}
          {status?.lastError && <p className="pr-automation-status-error" role="alert">{status.lastError}</p>}
          {status?.latestSession && <a href={`${agentSessionPath(status.latestSession)}${window.location.search}`}>
            Open latest PR chat <span className="material-symbols-rounded" aria-hidden="true">arrow_outward</span>
          </a>}
        </div>}
      </header>
      {!settings ? <div className="pr-automation-loading" aria-live="polite">
        <p>{error || "Loading auto-review settings…"}</p>
        {error && <button type="button" onClick={() => { setError(""); setReload((count) => count + 1); }}>Retry</button>}
      </div> : <form className="pr-automation-form" onSubmit={save} noValidate aria-busy={busy}>
        {(error || invalidFields.length > 0) && <div className="pr-automation-errors" role="alert" tabIndex={-1} ref={errorSummary}>
          <strong>{error ? "Could not save PR auto-review" : "Check these settings"}</strong>
          {error ? <p>{error}</p> : <ul>{invalidFields.map(([field, detail]) => (
            <li key={field}><a href={`#${fieldId(field as Field)}`}>{detail}</a></li>
          ))}</ul>}
        </div>}
        <fieldset className="pr-automation-form-body" disabled={busy}>
          <label className="review-toggle-row pr-automation-enable">
            <span className="review-toggle-label">
              <span className="material-symbols-rounded review-toggle-icon" aria-hidden="true">rate_review</span>
              <span>
                <strong>Enable PR auto-review</strong>
                <small className="review-toggle-desc" id={`${id}-enable-description`}>Send reviews and feedback to the linked Sloppy chat.</small>
              </span>
            </span>
            <span className="agent-tools-switch">
              <input type="checkbox" aria-label="Enable PR auto-review" aria-describedby={`${id}-enable-description`}
                checked={settings.enabled} onChange={(event) => update({ enabled: event.target.checked })} />
              <span className="agent-tools-switch-track" aria-hidden="true" />
            </span>
          </label>
          <div className="pr-automation-section">
            <h4 className="review-approval-title">Setup</h4>
            <fieldset className="pr-automation-source" id={fieldId("source")} tabIndex={-1} {...invalidProps("source")}>
              <legend>Event source</legend>
              <div className="pr-automation-source-options">
                <label className="pr-automation-source-option">
                  <input type="radio" name={`${id}-source`} checked={github} onChange={() => { setSource("github"); update({}); }} />
                  <span className="material-symbols-rounded" aria-hidden="true">webhook</span>
                  <span>GitHub webhook</span>
                </label>
                <label className="pr-automation-source-option">
                  <input type="radio" name={`${id}-source`} checked={!github} onChange={() => { setSource("provider"); update({}); }} />
                  <span className="material-symbols-rounded" aria-hidden="true">source</span>
                  <span>{provider?.displayName || "Project source control provider"}</span>
                </label>
              </div>
              {fieldError("source")}
              {!github && !providerSupported && !invalid("source") && <p>Set a repository path and a provider with PR automation support in the project settings.</p>}
            </fieldset>
            <div className="entry-form-grid pr-automation-fields">
              <div>
                <label htmlFor={fieldId("account")}>{github ? "GitHub username" : "Account username"}</label>
                <input id={fieldId("account")} {...invalidProps("account")} value={settings.account}
                  onChange={(event) => update({ account: event.target.value })} autoComplete="off" />
                {fieldError("account")}
              </div>
              <div>
                <WorkPicker inputId={fieldId("agent")} inputAttributes={invalidProps("agent")}
                  label="Review agent" value={settings.agentId} options={agents} onChange={(agentId) => update({ agentId })} />
                {fieldError("agent")}
              </div>
              {github ? <div>
                <label htmlFor={fieldId("repository")}>GitHub repository</label>
                <input id={fieldId("repository")} {...invalidProps("repository")} value={settings.githubRepository ?? ""} placeholder="owner/repository"
                  autoComplete="off" onChange={(event) => update({ githubRepository: event.target.value })} />
                {fieldError("repository")}
              </div> : <div>
                <label htmlFor={fieldId("interval")}>Polling interval (seconds)</label>
                <input id={fieldId("interval")} {...invalidProps("interval")} type="number" min="30" max="3600" value={interval}
                  onChange={(event) => { setIntervalValue(event.target.value); update({}); }} />
                {fieldError("interval")}
              </div>}
              <div>
                <label htmlFor={fieldId("scope")}>{github ? "PR numbers" : "PR IDs"} <small>(optional)</small></label>
                <input id={fieldId("scope")} {...invalidProps("scope")} value={reviewScope} placeholder="All matching PRs"
                  onChange={(event) => { setReviewScope(event.target.value); update({}); }} />
                {fieldError("scope")}
              </div>
            </div>
            {github && <details className="pr-automation-webhook">
              <summary>GitHub webhook setup</summary>
              <ol>
                <li>Connect GitHub Access in Sloppy so the agent can read the diff.</li>
                <li>Set <code>SLOPPY_GITHUB_PR_WEBHOOK_SECRET</code> on Sloppy Core.</li>
                <li>In GitHub, create a JSON webhook at your Core HTTPS address with the path <code>/v1/pr-automation/github/webhook</code> and the same secret.</li>
                <li>Subscribe to Pull requests, Pull request reviews, Pull request review comments, and Issue comments.</li>
              </ol>
            </details>}
          </div>
          <div className="review-section-divider" aria-hidden="true" />
          <fieldset className="pr-automation-triggers" id={fieldId("triggers")} tabIndex={-1} {...invalidProps("triggers")}>
            <legend className="review-approval-title">Review triggers</legend>
            {fieldError("triggers")}
            {TRIGGERS.filter((trigger) => github || !trigger.githubOnly).map((trigger) => <label key={trigger.id} className="pr-automation-trigger">
              <input type="checkbox" checked={settings.kinds.includes(trigger.id)} aria-label={trigger.label}
                aria-describedby={`${id}-${trigger.id}`} onChange={(event) => update({
                  kinds: event.target.checked ? [...settings.kinds, trigger.id] : settings.kinds.filter((kind) => kind !== trigger.id)
                })} />
              <span><strong>{trigger.label}</strong><small id={`${id}-${trigger.id}`}>{trigger.description}</small></span>
            </label>)}
            {github && settings.kinds.includes("review_requested") && <label className="pr-automation-trigger pr-automation-trigger-extra">
              <input type="checkbox" checked={settings.reviewNewGitHubPullRequests === true}
                onChange={(event) => update({ reviewNewGitHubPullRequests: event.target.checked })} />
              <span>Also review all new PRs by others in this repository</span>
            </label>}
          </fieldset>
          <div className="entry-form-grid pr-automation-rules">
            <div>
              <label htmlFor={`${id}-review-rules`}>Review rules <small>(optional)</small></label>
              <textarea id={`${id}-review-rules`} aria-describedby={`${id}-review-rules-help`} rows={4}
                maxLength={REVIEW_INSTRUCTIONS_LIMIT} value={settings.reviewInstructions ?? ""}
                placeholder="Check API compatibility, migrations, and missing tests."
                onChange={(event) => update({ reviewInstructions: event.target.value })} />
              <p id={`${id}-review-rules-help`}>Applies to new auto-reviews and feedback in this project. Leave blank for standard review criteria.</p>
            </div>
          </div>
          <footer className="pr-automation-actions">
            <button type="submit" className="settings-primary-action">{busy ? "Saving…" : "Save PR auto-review"}</button>
            {message && <p role="status">{message}</p>}
          </footer>
        </fieldset>
      </form>}
    </section>
  );
}
