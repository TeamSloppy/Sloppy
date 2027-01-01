import type { WorkspaceElement } from "./types";

export type CardType = "text" | "document" | "image" | "table";

export function cardType(card: WorkspaceElement) {
  if (card.kind === "sticky") return "text";
  if (card.kind === "text" && card.data.cardType === "document") return "document";
  return card.kind;
}

export function linkData(value: string) {
  try {
    const url = new URL(value.trim());
    if (!["http:", "https:"].includes(url.protocol) || /\s/.test(value.trim())) return null;
    return url;
  } catch { return null; }
}

export function readImage(file: Blob): Promise<string> {
  if (file.size > 2 * 1024 * 1024) throw new Error("Choose an image smaller than 2 MB, or paste its HTTPS link.");
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result));
    reader.onerror = () => reject(new Error("Could not read the image."));
    reader.readAsDataURL(file);
  });
}

export function pastedCard(text: string): { type: CardType; data: Record<string, unknown> } {
  const url = linkData(text);
  if (url && /\.(png|jpe?g|gif|webp|avif)$/i.test(url.pathname)) {
    return { type: "image", data: { url: url.href, title: url.hostname } };
  }
  if (url) return { type: "document", data: { title: url.hostname, url: url.href, text: url.href } };
  if (text.includes("\t")) {
    const [columns, ...rows] = text.trimEnd().split(/\r?\n/).map(line => line.split("\t"));
    return { type: "table", data: { columns, rows } };
  }
  return { type: "text", data: { text } };
}
