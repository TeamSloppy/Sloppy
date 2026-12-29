import React, { useCallback, useEffect, useRef, useState } from "react";
import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";
import rehypeRaw from "rehype-raw";
import rehypeSanitize from "rehype-sanitize";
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
type Provider = { id: string; displayName: string; capabilities?: string[] };
type Inbox = { items: Review[]; providers: Provider[]; failures: Record<string, string> };
type OpenChat = (agentId: string, sessionId: string) => void;

function ReviewMarkdown({ text, baseURL }: { text: string; baseURL: string }) {
  return <div className="markdown-body desktop-review-markdown">
    <ReactMarkdown remarkPlugins={[remarkGfm]} rehypePlugins={[rehypeRaw, rehypeSanitize]}
      urlTransform={(value) => {
        try {
          const url = new URL(value, baseURL);
          return url.protocol === "https:" || url.protocol === "http:" ? url.href : undefined;
        } catch { return undefined; }
      }}
      components={{
        a: ({ node: _node, ...props }) => <a {...props} target="_blank" rel="noopener noreferrer" />,
        img: ({ src, alt }) => src ? <a href={src} target="_blank" rel="noopener noreferrer">{alt || "Open image"}</a> : <>{alt}</>,
        table: ({ node: _node, ...props }) => <div className="desktop-review-table"><table {...props} /></div>
      }}>
      {text}
    </ReactMarkdown>
  </div>;
}

function ReviewCredentialDialog({ provider, onClose, onChanged }: {
  provider: Provider;
  onClose: () => void;
  onChanged: () => void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const path = `/v1/code-review-credentials/${encodeURIComponent(provider.id)}`;
  const load = useCallback(() => desktopRequest<{ isConfigured: boolean }>(path), [path]);
  const { data, busy, error, refresh } = useDesktopData(load);
  const [token, setToken] = useState("");
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState("");
  useEffect(() => { dialog.current?.showModal(); }, []);

  async function update(method: "PUT" | "DELETE") {
    if (saving || (method === "PUT" && !token.trim())) return;
    setSaving(true);
    setMessage("");
    try {
      const status = await desktopRequest<{ isConfigured: boolean }>(path, method, method === "PUT" ? { token: token.trim() } : undefined);
      if (status.isConfigured !== (method === "PUT")) throw new Error("Core did not confirm the credential change.");
      setToken("");
      onChanged();
      onClose();
    } catch (reason) {
      setMessage(reason instanceof Error ? reason.message : "Could not update the token.");
    } finally { setSaving(false); }
  }

  return <dialog ref={dialog} className="desktop-review-credential" aria-label={`${provider.displayName} access`}
    onCancel={(event) => { event.preventDefault(); if (!saving) onClose(); }}>
    <form onSubmit={(event) => { event.preventDefault(); void update("PUT"); }}>
      <h2>{provider.displayName} access</h2>
      <p>{provider.id === "arcadia-code-review" ? "Paste your Arcanum access token to load discussions and diffs." : "Paste a provider access token."} Sloppy Core stores it in its credential store.</p>
      <label>Access token<input type="password" autoComplete="off" value={token} onChange={(event) => setToken(event.target.value)} autoFocus /></label>
      {busy && <p role="status">Checking token status…</p>}
      {data?.isConfigured && <p role="status">A token is saved</p>}
      {error && <p role="alert">{error} <button type="button" onClick={refresh}>Retry</button></p>}
      {message && <p role="alert">{message}</p>}
      <footer>
        {data?.isConfigured && <button type="button" disabled={saving || busy} onClick={() => void update("DELETE")}>Remove token</button>}
        <button type="button" disabled={saving} onClick={onClose}>Cancel</button>
        <button type="submit" className="desktop-primary" disabled={saving || busy || !token.trim()}>Save token</button>
      </footer>
    </form>
  </dialog>;
}

function PullRequestDetail({ review, onChat, credentialRevision, onConfigure }: {
  review: Review;
  onChat: OpenChat;
  credentialRevision: number;
  onConfigure?: () => void;
}) {
  const path = "/v1/code-reviews/" + encodeURIComponent(review.providerId) + "/" + encodeURIComponent(review.id);
  const load = useCallback(async () => {
    const [detail, agents] = await Promise.all([desktopRequest<Detail>(path + "?maxDiffBytes=1048576"), fetchAgents()]);
    return { detail, agents: (agents || []).map((agent) => ({ id: String(agent.id), label: String(agent.displayName || agent.id) })) };
  }, [path]);
  const { data, busy, error, refresh } = useDesktopData(load);
  useEffect(() => { if (credentialRevision > 0) void refresh(); }, [credentialRevision, refresh]);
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
      {data.detail.description && <ReviewMarkdown text={data.detail.description} baseURL={review.url} />}
      <div className="desktop-section-actions desktop-review-chat-actions">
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
      {data.detail.commentsError && <div className="desktop-review-access">
        <p role="alert">{data.detail.commentsError}</p>
        {onConfigure && <button type="button" onClick={onConfigure}>Configure access token</button>}
      </div>}
      {data.detail.comments.map((item) => <article className="desktop-section-item" key={item.id}>
        <small>{[item.author, item.filePath].filter(Boolean).join(" · ")}</small>
        <ReviewMarkdown text={item.body} baseURL={review.url} />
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
  const [credentialProvider, setCredentialProvider] = useState<Provider | null>(null);
  const [credentialRevision, setCredentialRevision] = useState(0);
  const load = useCallback(() => {
    const roles = role === "All" ? "authored,review_requested" : role === "Reviewing" ? "review_requested" : "authored";
    return desktopRequest<Inbox>("/v1/code-reviews?state=" + filter.toLowerCase() + "&roles=" + roles + "&limit=100");
  }, [filter, role]);
  const { data, error, busy, refresh } = useDesktopData(load);
  const items = (data?.items || []).filter((item) => (!provider || provider === item.providerId) &&
    [item.title, item.repository, item.author, item.number].join(" ").toLowerCase().includes(query.trim().toLowerCase()));
  const current = items.find((item) => item.providerId + "/" + item.id === selected) || items[0];
  const credentialProviders = (data?.providers || []).filter((item) => item.capabilities?.includes("host_credentials"));
  const currentProvider = credentialProviders.find((item) => item.id === current?.providerId);

  return <DesktopSection title="Pull Requests" busy={busy} error={error} refresh={refresh}
    actions={<DesktopFilter label="Your role" options={["All", "Reviewing", "Authored"]} value={role} onChange={setRole} />}>
    <div className="desktop-review-search">
      <input type="search" aria-label="Search pull requests" placeholder="Search pull requests" value={query} onChange={(event) => setQuery(event.target.value)} />
      {credentialProviders.map((item) => <button key={item.id} type="button" onClick={() => setCredentialProvider(item)}
        aria-label={`Configure ${item.displayName} token`} title={`Configure ${item.displayName} token`}>
        <span className="material-symbols-rounded" aria-hidden="true">key</span>{item.displayName} access
      </button>)}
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
      <PullRequestDetail key={current.providerId + "/" + current.id} review={current} onChat={onChat} credentialRevision={credentialRevision}
        onConfigure={currentProvider ? () => setCredentialProvider(currentProvider) : undefined} />
    </div>}
    {credentialProvider && <ReviewCredentialDialog key={credentialProvider.id} provider={credentialProvider}
      onClose={() => setCredentialProvider(null)} onChanged={() => { setCredentialRevision((value) => value + 1); void refresh(); }} />}
  </DesktopSection>;
}
