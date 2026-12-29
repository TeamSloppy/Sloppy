import { createHash } from "node:crypto";

export const defaultServer = "http://127.0.0.1:25101";

export function normalizeServer(input) {
  const value = typeof input === "string" ? input.trim() : "";
  if (!value || value.length > 2048) {
    throw new Error("Enter the Sloppy Core address.");
  }
  let url;
  try {
    url = new URL(value.includes("://") ? value : `http://${value}`);
  } catch {
    throw new Error("Enter a host and port or a full HTTPS URL.");
  }
  if (!["http:", "https:"].includes(url.protocol) || url.username || url.password ||
      url.pathname !== "/" || url.search || url.hash) {
    throw new Error("Use a server address without credentials, a path, or a query.");
  }
  const loopback = ["localhost", "[::1]"].includes(url.hostname) || /^127\.(\d{1,3}\.){2}\d{1,3}$/.test(url.hostname);
  if (url.protocol === "http:" && !loopback) {
    throw new Error("Use HTTPS for a remote Sloppy Core.");
  }
  return url.origin;
}

export function dashboardHost(server) {
  const hash = createHash("sha256").update(server).digest("hex").slice(0, 32);
  return `${hash}.localhost`;
}

export async function checkServer(server, fetcher = fetch) {
  let response;
  try {
    response = await fetcher(`${server}/health`, {
      redirect: "error",
      signal: AbortSignal.timeout(6000),
      headers: { accept: "application/json" }
    });
  } catch {
    throw new Error("Could not reach Sloppy Core. Check the address and whether the server is running.");
  }

  const health = response.ok ? await response.json().catch(() => null) : null;
  if (health?.status !== "ok" || !Number.isInteger(health.pid)) {
    throw new Error("This address did not return a Sloppy Core health response. Use the Core API port.");
  }
}
