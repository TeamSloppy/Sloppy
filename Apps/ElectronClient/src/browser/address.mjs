export function website(input) {
  const url = typeof input === "string" && URL.parse(input);
  if (!url || !["http:", "https:"].includes(url.protocol) || url.username || url.password) return null;
  return url.href;
}

export function destination(input, engine = "google") {
  const text = typeof input === "string" ? input.trim() : "";
  if (!text || text.length > 8192) return null;
  if (/^https?:/i.test(text)) return website(text);
  if (!/\s/.test(text)) {
    const host = URL.parse("https://" + text);
    if (host?.hostname === "localhost" || host?.hostname === "[::1]" || host?.hostname.startsWith("127.")) {
      return website("http://" + text);
    }
    if (host && (host.hostname.includes(".") || host.hostname.startsWith("["))) return website(host.href);
  }
  if (/^[a-z][a-z\d.+-]*:/i.test(text)) return null;
  const url = new URL(engine === "duckduckgo" ? "https://duckduckgo.com/" :
    engine === "bing" ? "https://www.bing.com/search" : "https://www.google.com/search");
  url.searchParams.set("q", text);
  return url.href;
}
