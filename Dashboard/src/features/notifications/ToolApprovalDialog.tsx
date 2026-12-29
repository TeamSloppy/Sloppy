import React, { useEffect, useRef, useState } from "react";
import {
  approveToolApproval,
  fetchPendingToolApprovals,
  rejectToolApproval
} from "../../api";

interface ToolApprovalRecord {
  id: string;
  status: "pending" | "approved" | "rejected" | "timed_out";
  approvalKind?: "risky_tool" | "missing_access";
  agentId: string;
  sessionId?: string;
  displaySessionId?: string;
  channelId?: string;
  topicId?: string;
  tool: string;
  arguments?: Record<string, unknown>;
  grants?: ToolApprovalGrant[];
  reason?: string;
  requestedBy?: string;
  createdAt: string;
  expiresAt: string;
}

interface ToolApprovalGrant {
  kind: "tool" | "directory";
  tool: string;
  operation?: string;
  resource?: string;
}

interface ToolApprovalDialogProps {
  approvalId: string;
  onClose: () => void;
  onResolved?: () => void;
  onNavigateToAgent?: (agentId: string, sessionId?: string) => void;
}

function formatDateTime(value?: string): string {
  if (!value) return "";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  return date.toLocaleString();
}

function formatArguments(value?: Record<string, unknown>): string {
  if (!value || Object.keys(value).length === 0) {
    return "{}";
  }
  try {
    return JSON.stringify(value, null, 2);
  } catch {
    return String(value);
  }
}

function formatApprovalKind(value?: ToolApprovalRecord["approvalKind"]): string {
  if (value === "missing_access") return "Missing access";
  if (value === "risky_tool") return "Risky tool";
  return "Tool approval";
}

function formatGrant(grant: ToolApprovalGrant): string {
  if (grant.kind === "tool") {
    return `Tool: ${grant.tool}`;
  }
  const operation = grant.operation ? `${grant.operation}: ` : "";
  return `${grant.tool} ${operation}${grant.resource || ""}`.trim();
}

export function ToolApprovalDialog({
  approvalId,
  onClose,
  onResolved,
  onNavigateToAgent
}: ToolApprovalDialogProps) {
  const [entry, setEntry] = useState<ToolApprovalRecord | null>(null);
  const [loading, setLoading] = useState(true);
  const [status, setStatus] = useState("");
  const [working, setWorking] = useState(false);
  const dialog = useRef<HTMLDialogElement>(null);
  const desktop = Boolean(globalThis.window?.__SLOPPY_CONFIG__?.desktopConnectionManaged);
  useEffect(() => { dialog.current?.showModal(); }, []);

  useEffect(() => {
    let cancelled = false;
    async function load() {
      const list = await fetchPendingToolApprovals();
      if (cancelled) return;
      if (Array.isArray(list)) {
        const found = (list as unknown as ToolApprovalRecord[]).find((approval) => approval.id === approvalId);
        setEntry(found ?? null);
      }
      setLoading(false);
    }
    load().catch(() => setLoading(false));
    return () => { cancelled = true; };
  }, [approvalId]);

  async function resolve(approved: boolean, scope: "once" | "session" = "once") {
    setWorking(true);
    setStatus("");
    let record;
    try {
      record = approved
        ? await approveToolApproval(approvalId, scope)
        : await rejectToolApproval(approvalId);
    } catch {
      setWorking(false);
      setStatus("The request failed. Check your connection and try again.");
      return;
    }

    if (record) {
      setStatus(approved && scope === "session" ? "Allowed for this session." : approved ? "Allowed once." : "Rejected.");
      onResolved?.();
      setTimeout(onClose, 700);
    } else {
      setStatus("Request not found or already resolved.");
      setEntry(null);
    }
  }

  function openSession() {
    if (!entry || !onNavigateToAgent) return;
    onClose();
    onNavigateToAgent(entry.agentId, entry.displaySessionId || entry.sessionId);
  }

  const content = (
      <div className="tg-modal" onClick={(e) => e.stopPropagation()}>
        <div className="tg-modal-header">
          <h3>Tool Approval</h3>
          <button type="button" className="tg-modal-close" aria-label="Close approval" onClick={onClose}>
            <span className="material-symbols-rounded">close</span>
          </button>
        </div>

        <div className="tg-modal-body">
          {loading && <p style={{ margin: 0, color: "var(--text-muted)" }}>Loading...</p>}

          {!loading && !entry && (
            <p style={{ margin: 0, color: "var(--text-muted)" }}>
              Request not found or already resolved.
            </p>
          )}

          {!loading && entry && (
            <>
              <div className="tg-modal-field">
                <span className="tg-modal-field-label">Tool</span>
                <span style={{ fontSize: "0.9rem" }}>{entry.tool}</span>
              </div>

              <div className="tg-modal-field">
                <span className="tg-modal-field-label">Request</span>
                <span style={{ fontSize: "0.9rem", color: "var(--text-muted)" }}>
                  {formatApprovalKind(entry.approvalKind)}
                </span>
              </div>

              {entry.grants && entry.grants.length > 0 && (
                <div className="tg-modal-field">
                  <span className="tg-modal-field-label">Access</span>
                  <div style={{ display: "grid", gap: 6 }}>
                    {entry.grants.map((grant, index) => (
                      <span
                        key={`${grant.kind}-${grant.tool}-${grant.operation || ""}-${grant.resource || ""}-${index}`}
                        style={{ fontSize: "0.86rem", color: "var(--text-muted)" }}
                      >
                        {formatGrant(grant)}
                      </span>
                    ))}
                  </div>
                </div>
              )}

              <div className="tg-modal-field">
                <span className="tg-modal-field-label">Reason</span>
                <span style={{ fontSize: "0.9rem", color: "var(--text-muted)" }}>
                  {entry.reason?.trim() || "No reason provided."}
                </span>
              </div>

              <div className="tg-modal-field">
                <span className="tg-modal-field-label">Agent</span>
                <span style={{ fontSize: "0.9rem", color: "var(--text-muted)" }}>
                  {entry.agentId}
                  {entry.displaySessionId || entry.sessionId ? ` / ${entry.displaySessionId || entry.sessionId}` : ""}
                  {entry.displaySessionId && entry.sessionId && entry.displaySessionId !== entry.sessionId
                    ? ` (subagent: ${entry.sessionId})`
                    : ""}
                </span>
              </div>

              {entry.expiresAt && <div className="tg-modal-field">
                <span className="tg-modal-field-label">Expires</span>
                <span style={{ fontSize: "0.9rem", color: "var(--text-muted)" }}>
                  {formatDateTime(entry.expiresAt)}
                </span>
              </div>}

              <div className="tg-modal-field">
                <span className="tg-modal-field-label">Arguments</span>
                <pre className="agent-chat-expandable-pre" style={{ maxHeight: 220 }}>
                  {formatArguments(entry.arguments)}
                </pre>
                {status && (
                  <span role="status" style={{ fontSize: "0.82rem", color: working ? "var(--text)" : "var(--danger)", marginTop: 4 }}>
                    {status}
                  </span>
                )}
              </div>
            </>
          )}
        </div>

        {!loading && entry && (
          <div className="tg-modal-actions">
            {onNavigateToAgent && (
              <button type="button" className="tg-modal-cancel hover-levitate" onClick={openSession} disabled={working}>
                View Session
              </button>
            )}
            <button
              type="button"
              className="tg-modal-cancel hover-levitate"
              onClick={() => void resolve(false)}
              disabled={working}
              style={{ color: "var(--text-muted)" }}
            >
              Reject
            </button>
            <button
              type="button"
              className="tg-modal-cancel hover-levitate"
              onClick={() => void resolve(true, "session")}
              disabled={working}
            >
              Allow for this session
            </button>
            <button
              type="button"
              className="tg-modal-submit hover-levitate"
              onClick={() => void resolve(true)}
              disabled={working}
            >
              Allow once
            </button>
          </div>
        )}

        {!loading && !entry && (
          <div className="tg-modal-actions">
            <button type="button" className="tg-modal-cancel" onClick={onClose}>
              Close
            </button>
          </div>
        )}
      </div>
  );
  if (desktop) return <dialog className="desktop-approval-dialog" ref={dialog} aria-label="Tool approval"
    onCancel={onClose} onClick={(event) => { if (event.target === dialog.current) onClose(); }}>
    {content}
  </dialog>;
  return <div className="tg-modal-overlay" onClick={onClose}>{content}</div>;
}
