import React, { useEffect, useState } from "react";
import {
  disconnectChatGPTPlan, fetchChatGPTPlan, startChatGPTPlan,
  type ChatGPTPlanStatus
} from "../../../shared/api/coreApi";

export function ChatGPTPlanConnection() {
  const [status, setStatus] = useState<ChatGPTPlanStatus | null>(null);
  const [pendingURL, setPendingURL] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    const controller = new AbortController();
    let timer: ReturnType<typeof setTimeout>;
    async function refresh() {
      try {
        const response = await fetchChatGPTPlan(controller.signal);
        if (controller.signal.aborted) return;
        setStatus(response);
        if (response.phase === "waiting") {
          timer = setTimeout(refresh, 1500);
        } else {
          setPendingURL(null);
        }
      } catch (failure) {
        if (!controller.signal.aborted) setError(failure instanceof Error ? failure.message : "Could not load ChatGPT plan status.");
      }
    }
    void refresh();
    return () => {
      controller.abort();
      clearTimeout(timer);
    };
  }, [pendingURL]);

  async function connect(newAccount = false) {
    const browser = window.open("about:blank", "_blank");
    if (browser) browser.opener = null;
    setError("");
    setBusy(true);
    try {
      const login = await startChatGPTPlan(newAccount);
      const url = new URL(login.authorizationURL);
      if (url.origin !== "https://auth.openai.com") throw new Error("Invalid ChatGPT sign-in URL.");
      if (browser) browser.location.replace(url.href);
      setPendingURL(url.href);
    } catch (failure) {
      browser?.close();
      setError(failure instanceof Error ? failure.message : "Could not start ChatGPT sign-in.");
    } finally {
      setBusy(false);
    }
  }

  async function disconnect() {
    setError("");
    setBusy(true);
    try {
      setStatus(await disconnectChatGPTPlan());
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : "Could not disconnect the ChatGPT plan.");
    } finally {
      setBusy(false);
    }
  }

  const connected = Boolean(status?.models.length);
  const waiting = pendingURL !== null || status?.phase === "waiting";
  return (
    <section className="entry-editor-card" aria-label="ChatGPT plan">
      <h4>ChatGPT plan</h4>
      <p className="placeholder-text">
        {connected
          ? `Using ChatGPT plan${status?.email ? ` for ${status.email}` : ""}. Choose a ChatGPT plan model to use it.`
          : "Use your ChatGPT plan for eligible models in Sloppy."}
      </p>
      <div className="provider-card-head">
        <button type="button" className="provider-card-action" onClick={() => connect()} disabled={busy || waiting || !status}>
          {connected ? "Reconnect ChatGPT" : "Continue with ChatGPT"}
        </button>
        {status?.email && (
          <button type="button" className="provider-card-action" onClick={() => connect(true)} disabled={busy || waiting}>
            Use another account
          </button>
        )}
        {connected && (
          <button type="button" className="provider-card-action" onClick={disconnect} disabled={busy || waiting}>
            Disconnect
          </button>
        )}
        <a href="https://chatgpt.com/settings/usage" target="_blank" rel="noreferrer">Manage usage</a>
      </div>
      {waiting && (
        <p role="status">
          Waiting for ChatGPT authorization.{" "}
          {pendingURL && <a href={pendingURL} target="_blank" rel="noreferrer">Open sign-in page</a>}
        </p>
      )}
      {(error || status?.message) && <p role="alert">{error || status?.message}</p>}
    </section>
  );
}
