import React, { useEffect, useRef, useState } from "react";
import { requestJson } from "../../shared/api/httpClient";

type Activity = "working" | "completed" | "approval" | "failed";
type SessionStatus = { runStage?: string; hasPendingInputRequest?: boolean };
const titles: Record<Activity, string> = {
  working: "Agent is working", completed: "Completed", approval: "Waiting for input or approval", failed: "Failed or interrupted"
};

function resolve(status: SessionStatus): Activity | undefined {
  if (status.hasPendingInputRequest || status.runStage === "paused") return "approval";
  if (["thinking", "searching", "responding"].includes(status.runStage || "")) return "working";
  if (status.runStage === "done") return "completed";
  if (status.runStage === "interrupted") return "failed";
}

export function DesktopChatActivity({ agentId, sessionId, updatedAt, selected, approval }: {
  agentId: string; sessionId: string; updatedAt?: string; selected: boolean; approval: boolean;
}) {
  const anchor = useRef<HTMLSpanElement>(null);
  const [visible, setVisible] = useState(false);
  const [activity, setActivity] = useState<Activity>();
  useEffect(() => {
    const element = anchor.current;
    if (!element) return;
    const observer = new IntersectionObserver(([entry]) => setVisible(entry.isIntersecting));
    observer.observe(element);
    return () => observer.disconnect();
  }, []);
  useEffect(() => {
    if (!visible) return;
    const controller = new AbortController();
    let timer: number;
    const path = `/v1/agents/${encodeURIComponent(agentId)}/sessions/${encodeURIComponent(sessionId)}/status`;
    async function check() {
      const { ok, data } = await requestJson<SessionStatus>({ path, signal: controller.signal });
      if (controller.signal.aborted) return;
      const next = ok && data ? resolve(data) : undefined;
      if (ok) setActivity(next);
      if (selected || next === "working" || next === "approval") timer = window.setTimeout(check, 2500);
    }
    void check();
    return () => { controller.abort(); window.clearTimeout(timer); };
  }, [agentId, sessionId, updatedAt, selected, visible]);

  const state = approval ? "approval" : activity;
  return <span ref={anchor} className="desktop-chat-activity" data-state={state} role={state ? "img" : undefined}
    title={state ? titles[state] : undefined} aria-label={state ? titles[state] : undefined} />;
}
