import React, { useCallback, useState } from "react";
import { fetchAgents } from "../../api";
import { DesktopEmpty, DesktopFilter, DesktopSection } from "./DesktopSection";
import { desktopRequest, useDesktopData } from "./desktopData";
import { WorkPicker } from "../work/WorkPicker";

type Review = {
  id: string;
  providerId: string;
  title: string;
  author?: string;
  number?: number;
  repository: string;
  url: string;
  state: string;
};
type Item = { id: string; author?: string; filePath?: string; body: string };
type Detail = { description?: string; sourceBranch?: string; targetBranch?: string; reviewers?: string[];
  comments: Item[]; commentsError?: string; diff: string; diffError?: string; diffTruncated: boolean };
type Inbox = { items: Review[]; providers: { id: string; displayName: string }[]; failures: Record<string, string> };
type OpenChat = (agentId: string, sessionId: string) => void;

function PullRequestDetail({ review, onChat }: { review: Review; onChat: OpenChat }) {
  const path = "/v1/code-reviews/" + encodeURIComponent(review.providerId) + "/" + encodeURIComponent(review.id);
  const load = useCallback(async () => {
    const [detail, agents] = await Promise.all([desktopRequest<Detail>(path + "?maxDiffBytes=1048576"), fetchAgents()]);
    return { detail, agents: (agents || []).map((agent) => ({ id: String(agent.id), label: String(agent.displayName || agent.id) })) };
  }, [path]);
  const { data, busy, error, refresh } = useDesktopData(load);
  const [agentId, setAgentId] = useState("");
  const [opening, setOpening] = useState(false);
  const [message, setMessage] = useState("");
  const selected = agentId || data?.agents[0]?.id;

  async function openChat() {
    if (!selected || opening) return;
    setOpening(true);
    setMessage("");
    try {
      const session = await desktopRequest<{ id: string }>(path + "/sessions", "POST", {
        repository: review.repository, title: review.title, agentId: selected
      });
      onChat(selected, session.id);
    } catch (reason) {
      setMessage(reason instanceof Error ? reason.message : "Could not open a review session.");
    } finally { setOpening(false); }
  }

  return <section>
    <h2>{review.title}</h2>
    <p>{[review.repository, review.author, review.state].filter(Boolean).join(" · ")}</p>
    {/^https?:\/\//i.test(review.url) && <a href={review.url} target="_blank" rel="noopener noreferrer">Open pull request ↗</a>}
    {busy && <p role="status">Loading pull request…</p>}
    {error && <p role="alert">{error} <button type="button" onClick={refresh}>Retry</button></p>}
    {data && <>
      {data.detail.sourceBranch && data.detail.targetBranch && <p><code>{data.detail.sourceBranch}</code> → <code>{data.detail.targetBranch}</code></p>}
      {!!data.detail.reviewers?.length && <p>Reviewers · {data.detail.reviewers.join(", ")}</p>}
      <p>{data.detail.description}</p>
      <div className="desktop-section-actions">
        <WorkPicker label="Review agent" value={selected || ""} options={data.agents} onChange={setAgentId} />
        <button type="button" disabled={!selected || opening} onClick={() => void openChat()}>Open review chat</button>
      </div>
      {message && <p role="alert">{message}</p>}
      <details>
        <summary>Changes</summary>
        {data.detail.diffError && <p role="alert">{data.detail.diffError}</p>}
        {data.detail.diffTruncated && <p>Showing a partial diff.</p>}
        <pre>{data.detail.diff || "No changes available."}</pre>
      </details>
      <h3>Discussion</h3>
      {!data.detail.commentsError && !data.detail.comments.length && <p>No comments yet.</p>}
      {data.detail.commentsError && <p role="alert">{data.detail.commentsError}</p>}
      {data.detail.comments.map((item) => <article className="desktop-section-item" key={item.id}>
        <small>{[item.author, item.filePath].filter(Boolean).join(" · ")}</small>
        <p>{item.body}</p>
      </article>)}
    </>}
  </section>;
}

export function DesktopPullRequests({ onChat }: { onChat: OpenChat }) {
  const [filter, setFilter] = useState("Open");
  const [role, setRole] = useState("All");
  const [provider, setProvider] = useState("");
  const [query, setQuery] = useState("");
  const [selected, setSelected] = useState("");
  const load = useCallback(() => {
    const roles = role === "All" ? "authored,review_requested" : role === "Reviewing" ? "review_requested" : "authored";
    return desktopRequest<Inbox>("/v1/code-reviews?state=" + filter.toLowerCase() + "&roles=" + roles + "&limit=100");
  }, [filter, role]);
  const { data, error, busy, refresh } = useDesktopData(load);
  const items = (data?.items || []).filter((item) => (!provider || provider === item.providerId) &&
    [item.title, item.repository, item.author, item.number].join(" ").toLowerCase().includes(query.trim().toLowerCase()));
  const current = items.find((item) => item.providerId + "/" + item.id === selected) || items[0];

  return <DesktopSection title="Pull Requests" busy={busy} error={error} refresh={refresh}
    actions={<DesktopFilter label="Your role" options={["All", "Reviewing", "Authored"]} value={role} onChange={setRole} />}>
    <div className="desktop-review-search">
      <input type="search" aria-label="Search pull requests" placeholder="Search pull requests" value={query} onChange={(event) => setQuery(event.target.value)} />
      <details className="desktop-work-tools">
        <summary aria-label="Filter pull requests"><span className="material-symbols-rounded" aria-hidden="true">filter_list</span>
          {filter}{provider && " · " + (data?.providers.find(item => item.id === provider)?.displayName || provider)}</summary>
        <div className="desktop-review-filters">
          <DesktopFilter label="Pull request state" options={["Open", "Closed", "Merged", "All"]} value={filter} onChange={setFilter} />
          <WorkPicker label="Provider" value={provider} options={[{ id: "", label: "All providers" },
            ...data?.providers.map(source => ({ id: source.id, label: source.displayName })) || []]} onChange={setProvider} />
        </div>
      </details>
    </div>
    {Object.entries(data?.failures || {}).map(([provider, issue]) => <p role="alert" key={provider}>{provider} · {issue}</p>)}
    {busy && !data && <p role="status">Loading pull requests…</p>}
    {data && !items.length && <DesktopEmpty icon="merge" title="No Pull Requests">Nothing matches the selected state, role, and provider.</DesktopEmpty>}
    {current && <div className="desktop-section-split">
      <section>
        {items.map((item) => <button key={item.providerId + "/" + item.id} type="button" className="desktop-list-item"
          aria-pressed={item === current} onClick={() => setSelected(item.providerId + "/" + item.id)}>
          <strong>{item.title}</strong><small>{item.repository} {item.number && "#" + item.number}</small>
        </button>)}
      </section>
      <PullRequestDetail key={current.providerId + "/" + current.id} review={current} onChat={onChat} />
    </div>}
  </DesktopSection>;
}
