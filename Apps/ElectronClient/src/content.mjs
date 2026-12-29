import { readFile } from "node:fs/promises";
import { extname, resolve, sep } from "node:path";

const mimeTypes = {
  ".css": "text/css",
  ".gif": "image/gif",
  ".html": "text/html",
  ".ico": "image/x-icon",
  ".jpeg": "image/jpeg",
  ".jpg": "image/jpeg",
  ".js": "text/javascript",
  ".json": "application/json",
  ".mjs": "text/javascript",
  ".mp3": "audio/mpeg",
  ".ogg": "audio/ogg",
  ".png": "image/png",
  ".svg": "image/svg+xml",
  ".wasm": "application/wasm",
  ".wav": "audio/wav",
  ".webp": "image/webp",
  ".woff": "font/woff",
  ".woff2": "font/woff2"
};

export function assetPath(root, pathname, allowRoutes) {
  let decoded;
  try {
    decoded = decodeURIComponent(pathname);
  } catch {
    return null;
  }
  if (!decoded.startsWith("/") || /[\\\0]/.test(decoded) ||
      decoded.split("/").some(part => part === ".." || part === ".")) {
    return null;
  }
  const route = decoded === "/" || (allowRoutes && !extname(decoded) &&
    !["/assets", "/fonts", "/vendor"].some(prefix => decoded === prefix || decoded.startsWith(`${prefix}/`)));
  const file = resolve(root, route ? "index.html" : `.${decoded}`);
  return file.startsWith(`${root}${sep}`) ? file : null;
}

export async function serveAsset(root, pathname, { allowRoutes = false, headers = {} } = {}) {
  const file = assetPath(root, pathname, allowRoutes);
  if (!file) return new Response(null, { status: 404 });

  try {
    const body = await readFile(file);
    return new Response(body, {
      headers: {
        ...headers,
        "content-type": mimeTypes[extname(file)] ?? "application/octet-stream",
        "x-content-type-options": "nosniff"
      }
    });
  } catch (error) {
    if (error.code !== "ENOENT" && error.code !== "EISDIR") throw error;
    return new Response(null, { status: 404 });
  }
}
