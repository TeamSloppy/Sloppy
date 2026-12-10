import { captureDashboardAuth } from "./dashboardAuth";
import { formatHttpError, requestJson, resolveApiBase } from "./httpClient";

export interface UIPluginPermission {
  capability: string;
  required: boolean;
  reason: string;
}

interface UIPluginManifest {
  id: string;
  name: string;
  version: string;
  description: string;
  permissions: UIPluginPermission[];
}

export interface UIPluginInstallation {
  manifest: UIPluginManifest;
  grants: string[];
}

export interface UIPluginPreview {
  previewId: string;
  manifest: UIPluginManifest;
  supportedCapabilities: string[];
}

export interface UIPluginAssets {
  entry: string;
  assets: { path: string; base64: string }[];
}

export interface UIPluginHealth {
  snapshot?: { status: string; version: string; updatedAt: string } | null;
  stale: boolean;
}

const prefix = "/v1/ui-plugins";
const supported = new Set(["core.health.read", "background.schedule"]);
const messages: Record<string, string> = {
  invalid_package: "Core rejected this ZIP or manifest. Choose a valid Sloppy plugin package.",
  unsupported_permission: "This plugin requires a permission that this Core does not support.",
  stale_preview: "The preview expired or the installation changed. Choose the ZIP again to review it.",
  invalid_grant: "Core rejected the selected permissions.",
  capacity_exceeded: "Core has reached its plugin capacity."
};

export function createUIPluginsClient() {
  const apiBase = resolveApiBase();
  const auth = captureDashboardAuth();
  function requireCurrentCore() {
    if (resolveApiBase() !== apiBase || captureDashboardAuth().revision !== auth.revision) {
      throw new Error("The connection changed. Close and reopen Plugins to continue.");
    }
  }
  async function send<T>(path: string, signal: AbortSignal, method: "GET" | "POST" | "PATCH" = "GET", body?: unknown) {
    signal.throwIfAborted();
    requireCurrentCore();
    const result = await requestJson<T>({ path, apiBase, signal, method, body });
    signal.throwIfAborted();
    requireCurrentCore();
    if (!result.ok || result.data === null) {
      const code = (result.data as { error?: string } | null)?.error;
      throw new Error((code && Object.prototype.hasOwnProperty.call(messages, code) && messages[code]) || formatHttpError(result.status, result.data));
    }
    return result.data;
  }
  return {
    list: (signal: AbortSignal) => send<UIPluginInstallation[]>(prefix, signal),
    preview: (archiveBase64: string, signal: AbortSignal) => send<UIPluginPreview>(`${prefix}/preview`, signal, "POST", { archiveBase64 }),
    activate: (previewId: string, grants: string[], signal: AbortSignal) => send<UIPluginInstallation>(`${prefix}/activate`, signal, "POST", { previewId, grants }),
    update: (id: string, grants: string[], signal: AbortSignal) => send<UIPluginInstallation>(`${prefix}/${encodeURIComponent(id)}`, signal, "PATCH", { grants }),
    archive: async (id: string, signal: AbortSignal) => (await send<{ archiveBase64: string }>(`${prefix}/${encodeURIComponent(id)}/package`, signal)).archiveBase64,
    panel: (id: string, signal: AbortSignal) => send<UIPluginAssets>(`${prefix}/${encodeURIComponent(id)}/panel`, signal),
    health: (id: string, signal: AbortSignal) => send<UIPluginHealth>(`${prefix}/${encodeURIComponent(id)}/health`, signal),
    refresh: (id: string, signal: AbortSignal) => send<UIPluginHealth>(`${prefix}/${encodeURIComponent(id)}/refresh`, signal, "POST", {}),
    supports: (capability: string) => supported.has(capability)
  };
}
