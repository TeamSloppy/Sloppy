import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { CoreApi } from "../../shared/api/coreApi";
import { parseAgentWorkerChannelId } from "../../views/Projects/utils";
import { UsageBreakdownView } from "../usage/UsageBreakdownView";
import { DesktopFilter } from "./DesktopSection";
import { desktopRequest, useDesktopData } from "./desktopData";

type Usage = { id: string; channelId: string; promptTokens: number; completionTokens: number; totalTokens: number;
  cachedInputTokens?: number; cacheCreationInputTokens?: number; reasoningTokens?: number };
type Total = { input: number; output: number; total: number; calls: number; cached: number; cacheCreated: number; reasoning: number };
const empty = (): Total => ({ input: 0, output: 0, total: 0, calls: 0, cached: 0, cacheCreated: 0, reasoning: 0 });
const localDay = (date: Date) => new Date(+date - date.getTimezoneOffset() * 60000).toISOString().slice(0, 10);

async function chatUsage(from: number, to: number, signal: AbortSignal) {
  const seen = new Set<string>();
  const totals = empty();
  const conversations = new Map<string, Total>();
  async function load(start: number, end: number) {
    signal.throwIfAborted();
    const query = new URLSearchParams({ from: new Date(start).toISOString(), to: new Date(end).toISOString() });
    const { items } = await desktopRequest<{ items: Usage[] }>("/v1/token-usage?" + query);
    signal.throwIfAborted();
    // Core returns at most 1,000 records. Split at whole seconds like ClientNative
    // and deduplicate the inclusive boundary before adding to totals.
    if (items.length >= 1000) {
      const mid = Math.floor((start + end) / 2000) * 1000;
      if (mid <= start || mid >= end) throw new Error("Too many usage records in a single second.");
      await load(start, mid);
      await load(mid, end);
      return;
    }
    for (const item of items) {
      if (seen.has(item.id)) continue;
      seen.add(item.id);
      const chat = conversations.get(item.channelId) || empty();
      for (const value of [chat, totals]) {
        value.input += item.promptTokens;
        value.output += item.completionTokens;
        value.total += item.totalTokens;
        value.cached += item.cachedInputTokens || 0;
        value.cacheCreated += item.cacheCreationInputTokens || 0;
        value.reasoning += item.reasoningTokens || 0;
        value.calls++;
      }
      conversations.set(item.channelId, chat);
    }
  }
  await load(from, to);
  return { totals, chats: [...conversations].sort((a, b) => b[1].total - a[1].total || a[0].localeCompare(b[0])) };
}

export function DesktopUsage({ api, onOpen }: { api: CoreApi; onOpen: (agentId: string, sessionId: string) => void }) {
  const [period, setPeriod] = useState("7 days");
  const [start, setStart] = useState(() => localDay(new Date(Date.now() - 6 * 86400000)));
  const [end, setEnd] = useState(() => localDay(new Date()));
  const [revision, setRevision] = useState(0);
  const task = useRef<AbortController | null>(null);
  useEffect(() => () => task.current?.abort(), []);
  const { from, to } = useMemo(() => {
    const a = new Date();
    const b = new Date();
    a.setHours(0, 0, 0, 0);
    if (period === "Custom") {
      const until = new Date(end + "T00:00");
      until.setDate(until.getDate() + 1);
      return { from: +new Date(start + "T00:00"), to: +until - 1 };
    }
    a.setDate(a.getDate() - (period === "Today" ? 0 : period === "7 days" ? 6 : 29));
    return { from: +a, to: +b };
  }, [start, end, period, revision]);
  const load = useCallback(async () => {
    task.current?.abort();
    if (!(to > from)) throw new Error("Choose an end date on or after the start date.");
    task.current = new AbortController();
    const [usage, sessions] = await Promise.all([chatUsage(from, to, task.current.signal),
      api.fetchAllAgentSessions({ limit: 500 }).catch(() => [])]);
    const titles = new Map((sessions || []).map(item => [`agent:${item.agentId}:session:${item.id}`, String(item.title || "")]));
    return { ...usage, titles };
  }, [from, to, api]);
  const { data, busy, error } = useDesktopData(load);
  return <section className="desktop-preferences">
    <h2>Usage</h2>
    <p>Model tokens and usage by chat, tool, MCP server, and skill.</p>
    <div className="desktop-pref-row"><small>Period</small>
      <DesktopFilter options={["Today", "7 days", "30 days", "Custom"]} value={period} label="Usage period" onChange={setPeriod} />
      <button type="button" onClick={() => setRevision(value => value + 1)} disabled={busy}>
        <span aria-hidden="true" className="material-symbols-rounded">refresh</span> Refresh
      </button>
    </div>
    {period === "Custom" && <div className="desktop-pref-row">
      <label>From<input type="date" value={start} onChange={event => setStart(event.target.value)} /></label>
      <label>To<input type="date" value={end} onChange={event => setEnd(event.target.value)} /></label>
    </div>}
    {error && <p role="alert">{error}</p>}
    {busy && <p role="status">Loading usage…</p>}
    {data && <>
      <dl className="desktop-usage-totals">
        {[["Total tokens", data.totals.total], ["Input", data.totals.input], ["Output", data.totals.output], ["Calls", data.totals.calls],
          ["Channels", data.chats.length], ["Cache reads", data.totals.cached], ["Cache writes", data.totals.cacheCreated], ["Reasoning", data.totals.reasoning]]
          .map(([title, amount]) => <div key={title}><dt>{title}</dt><dd>{amount.toLocaleString()}</dd></div>)}
      </dl>
      <small>Recorded token counts by channel. Some providers omit usage details. Subscription costs are excluded.</small>
      {!data.chats.length && <div className="desktop-usage-empty"><span className="material-symbols-rounded" aria-hidden="true">bar_chart</span>
        <h3>No recorded usage</h3><p>No model calls in this period reported token counts.</p></div>}
      {data.chats.map(([channel, totals]) => {
        const session = parseAgentWorkerChannelId(channel);
        return <article className="desktop-pref-row" key={channel}>
          <div><strong>{data.titles.get(channel) || channel}</strong>
            <small>{totals.calls} {totals.calls === 1 ? "call" : "calls"} · {totals.total.toLocaleString()} tokens</small></div>
          {session?.sessionId && <button type="button" onClick={() => onOpen(session.agentId, session.sessionId)}>Open chat</button>}
        </article>;
      })}
    </>}
    {to > from && <UsageBreakdownView coreApi={api} from={new Date(from).toISOString()} to={new Date(to).toISOString()} revision={revision} />}
  </section>;
}
