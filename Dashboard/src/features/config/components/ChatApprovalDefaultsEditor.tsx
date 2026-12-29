import React from "react";
import { ChatApprovalModePicker } from "../../agents/components/ChatApprovalModePicker";
import type { SessionApprovalMode } from "../../../shared/api/coreApi";
import "./chatApprovalDefaults.css";

export function ChatApprovalDefaultsEditor({ mode, onChange }: {
  mode: SessionApprovalMode;
  onChange: (mode: SessionApprovalMode) => void;
}) {
  const desktop = Boolean(globalThis.window?.__SLOPPY_CONFIG__?.desktopConnectionManaged);
  if (desktop) return <section className="desktop-pref-block desktop-chat-defaults" aria-label="New chat defaults">
    <h3>New chats</h3>
    <div className="desktop-pref-row">
      <span>Default approval mode</span>
      <ChatApprovalModePicker mode={mode} busy={false} disabled={false} error="" unavailable={false}
        onSelect={onChange} onRetry={() => {}} />
    </div>
    <p>Applies to new chats and standalone workers on this server. Existing chats keep their saved mode.</p>
  </section>;
  return <section className="chat-approval-default-settings" aria-label="New chat defaults">
    <h3>Default approval mode</h3>
    <ChatApprovalModePicker mode={mode} busy={false} disabled={false} error="" unavailable={false}
      onSelect={onChange} onRetry={() => {}} />
    <p>Applies to new chats and standalone workers on this server. Subagents and workers launched from a chat inherit that chat’s mode. Existing chats keep their saved mode.</p>
  </section>;
}
