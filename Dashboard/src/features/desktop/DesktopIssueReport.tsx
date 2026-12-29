import React, { useEffect, useRef, useState } from "react";

// Core's support endpoint can upload logs during report preparation. Keep the
// desktop draft local and only open GitHub after the author reviews its text.
export function DesktopIssueReport({ onClose }: { onClose: () => void }) {
  const panel = useRef<HTMLDialogElement>(null);
  const [summary, setSummary] = useState("");
  const [steps, setSteps] = useState("");
  const [expected, setExpected] = useState("");
  const [environment, setEnvironment] = useState("Sloppy Electron");
  const [error, setError] = useState("");
  const [copied, setCopied] = useState(false);
  useEffect(() => {
    const element = panel.current;
    element?.showModal();
    void window.sloppyDesktop?.version().then(({ current }) =>
      setEnvironment(value => value === "Sloppy Electron" ? value + " " + current : value)).catch(() => {});
    return () => element?.close();
  }, []);
  const details = { summary: summary.trim(), "expected-behavior": expected.trim(),
    "steps-to-reproduce": steps.trim(), environment: environment.trim() };
  const query = new URLSearchParams({ template: "report-an-issue.yml", title: "[Bug]: " + details.summary, ...details });
  const url = "https://github.com/TeamSloppy/Sloppy/issues/new?" + query;
  const long = url.length > 7000;
  async function copy() {
    try {
      await navigator.clipboard.writeText([details.summary, expected && "Expected behavior\n" + expected,
        steps && "Steps to reproduce\n" + steps, environment].filter(Boolean).join("\n\n"));
      setCopied(true);
      setError("");
    } catch { setError("Could not copy the report. Select the text to copy it manually."); }
  }
  return <dialog ref={panel} className="desktop-issue-dialog desktop-preferences" aria-labelledby="desktop-issue-title"
    onCancel={event => { event.preventDefault(); onClose(); }} onInput={() => setCopied(false)}>
    <h2 id="desktop-issue-title">Report an Issue</h2>
    <p>Review the text before opening GitHub. Logs, account details, and server addresses are excluded.</p>
    <label>Summary<input autoFocus required value={summary} maxLength={160} placeholder="What went wrong?"
      onChange={event => setSummary(event.target.value)} /></label>
    <label>Steps to reproduce<textarea rows={4} value={steps} placeholder="How can we reproduce this?"
      onChange={event => setSteps(event.target.value)} /></label>
    <label>Expected behavior<textarea rows={2} value={expected} placeholder="What did you expect to happen?"
      onChange={event => setExpected(event.target.value)} /></label>
    <label>Environment<input value={environment} onChange={event => setEnvironment(event.target.value)} /></label>
    {long && <p role="alert">This report is too long for a link. Copy the draft and paste it into the GitHub form.</p>}
    {error && <p role="alert">{error}</p>}
    <div className="desktop-pref-actions">
      <button type="button" onClick={onClose}>Cancel</button>
      <button type="button" disabled={!details.summary} onClick={() => void copy()}>{copied ? "Copied" : "Copy draft"}</button>
      <button type="button" disabled={!details.summary} className="desktop-prominent" onClick={() => {
        window.open(long ? "https://github.com/TeamSloppy/Sloppy/issues/new?template=report-an-issue.yml" : url, "_blank", "noopener,noreferrer");
      }}>Open GitHub form</button>
    </div>
    <small>Submit the issue on GitHub when you’re ready.</small>
  </dialog>;
}
