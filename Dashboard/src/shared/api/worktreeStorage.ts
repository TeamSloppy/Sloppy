import { formatHttpError, requestJson } from "./httpClient";

export interface WorktreeStorageStatus {
  limitGB: number;
  usedBytes: number;
}

interface WorktreeStorageCleanup {
  storage: WorktreeStorageStatus;
  removedCount: number;
}

const worktreeStoragePath = "/v1/config/worktrees";

async function requestWorktreeStorage<Response>(path: string, method: "GET" | "PUT" | "POST", body?: { limitGB: number }) {
  const { ok, status, data } = await requestJson<Response>({ path, method, body });
  if (!ok || data === null) {
    throw new Error(status === 404
      ? "Update Sloppy Core to manage worktree storage."
      : formatHttpError(status, data));
  }
  return data;
}

export function fetchWorktreeStorage() {
  return requestWorktreeStorage<WorktreeStorageStatus>(worktreeStoragePath, "GET");
}

export function setWorktreeStorageLimit(limitGB: number) {
  return requestWorktreeStorage<WorktreeStorageStatus>(worktreeStoragePath, "PUT", { limitGB });
}

export function cleanWorktreeStorage() {
  return requestWorktreeStorage<WorktreeStorageCleanup>(`${worktreeStoragePath}/cleanup`, "POST");
}
