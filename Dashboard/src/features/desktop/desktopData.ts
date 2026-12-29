import { useCallback, useEffect, useRef, useState } from "react";
import { formatHttpError, requestJson } from "../../shared/api/httpClient";

export async function desktopRequest<T>(path: string, method: "GET" | "POST" | "PATCH" | "PUT" | "DELETE" = "GET", body?: unknown) {
  const result = await requestJson<T>({ path, method, body });
  if (!result.ok || result.data == null) throw new Error(formatHttpError(result.status, result.data));
  return result.data;
}

// Refresh replaces the current request, including when a write completes before a read.
export function useDesktopData<T>(load: () => Promise<T>, pollMs?: number) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const revision = useRef(0);

  const refresh = useCallback(async () => {
    const current = ++revision.current;
    setBusy(true);
    try {
      const result = await load();
      if (current === revision.current) {
        setData(result);
        setError("");
      }
    } catch (reason) {
      if (current === revision.current) setError(reason instanceof Error ? reason.message : "Could not load data.");
    } finally {
      if (current === revision.current) setBusy(false);
    }
  }, [load]);

  useEffect(() => {
    setData(null);
    void refresh();
    const timer = pollMs && window.setInterval(() => { if (!document.hidden) void refresh(); }, pollMs);
    return () => { revision.current++; if (timer) window.clearInterval(timer); };
  }, [refresh, pollMs]);
  return { data, error, busy, refresh };
}
