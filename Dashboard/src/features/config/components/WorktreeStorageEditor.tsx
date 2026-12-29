import React, { useEffect, useState } from "react";
import {
  cleanWorktreeStorage,
  fetchWorktreeStorage,
  setWorktreeStorageLimit,
  type WorktreeStorageStatus
} from "../../../shared/api/worktreeStorage";
import "./worktreeStorage.css";

const gigabytes = new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 });

export function WorktreeStorageEditor() {
  const [storage, setStorage] = useState<WorktreeStorageStatus | null>(null);
  const [limit, setLimit] = useState("");
  const [busy, setBusy] = useState(true);
  const [error, setError] = useState("");
  const [feedback, setFeedback] = useState("");
  const desktop = Boolean(globalThis.window?.__SLOPPY_CONFIG__?.desktopConnectionManaged);
  const limitGB = Number(limit);
  const validLimit = Number.isInteger(limitGB) && limitGB >= 1 && limitGB <= 9_223_372_036;

  async function perform(action: () => Promise<void>) {
    setBusy(true);
    setError("");
    setFeedback("");
    try {
      await action();
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure));
    } finally {
      setBusy(false);
    }
  }

  function load() {
    return perform(async () => {
      const current = await fetchWorktreeStorage();
      setLimit((draft) => !storage || draft === String(storage.limitGB) ? String(current.limitGB) : draft);
      setStorage(current);
    });
  }

  useEffect(() => { void load(); }, []);

  function save() {
    return perform(async () => {
      const current = await setWorktreeStorageLimit(limitGB);
      setStorage(current);
      setLimit(String(current.limitGB));
      setFeedback("Worktree limit saved.");
    });
  }

  function cleanup() {
    if (!window.confirm("Remove clean worktrees of completed, merged tasks? Their Git branches are kept.")) return;
    void perform(async () => {
      const result = await cleanWorktreeStorage();
      setStorage(result.storage);
      const count = result.removedCount;
      setFeedback(count === 0 ? "No worktrees were eligible for cleanup." : `Removed ${count} ${count === 1 ? "worktree" : "worktrees"}.`);
    });
  }

  return (
    <section className={desktop ? "desktop-preferences" : "entry-editor-card"} aria-label="Worktree storage" aria-busy={busy}>
      {desktop && <><p>Disk usage, storage limit, and cleanup.</p><h3>Worktree storage</h3></>}
      {storage ? <>
        <div className={desktop ? "desktop-pref-row" : "entry-editor-head"}>
          {desktop && <span>Disk usage</span>}
          <strong>{gigabytes.format(storage.usedBytes / 1_000_000_000)} GB of {storage.limitGB} GB used</strong>
        </div>
        <form className={desktop ? "desktop-pref-block" : "entry-form-grid worktree-storage-form"} onSubmit={(event) => {
          event.preventDefault();
          if (!busy && validLimit && limitGB !== storage.limitGB) void save();
        }}>
          <label className={desktop ? "desktop-pref-row" : undefined}>
            Storage limit (GB)
            <input type="number" min="1" max="9223372036" step="1" required value={limit}
              onChange={(event) => setLimit(event.target.value)} disabled={busy} />
          </label>
          <div>
            <button type="submit" className="settings-primary-action" disabled={busy || !validLimit || limitGB === storage.limitGB}>Save limit</button>
          </div>
        </form>
        <p className="worktree-storage-detail">Sloppy checks this limit when it creates a checkout. Lowering the limit keeps existing worktrees.</p>
        <p className="worktree-storage-detail">Sloppy removes clean worktrees after their tasks are complete and Git confirms the merge.</p>
        <div className="worktree-storage-actions">
          <button type="button" onClick={cleanup} disabled={busy}>Clean up worktrees…</button>
          <button type="button" onClick={() => void load()} disabled={busy}>Refresh usage</button>
        </div>
      </> : !busy && <button type="button" onClick={() => void load()}>Retry</button>}
      {busy && <p role="status">Checking worktree storage…</p>}
      {feedback && <p role="status">{feedback}</p>}
      {error && <p role="alert">{error}</p>}
    </section>
  );
}
