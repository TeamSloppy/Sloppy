import { mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";

export function createConsoleStore(directory, safeStorage) {
  return encryptedStore(join(directory, "console-session.bin"), safeStorage, (session) =>
    typeof session?.accessToken === "string" && typeof session.refreshToken === "string" && Number.isFinite(session.expiresAt));
}

export function createDeviceStore(directory, safeStorage, accountID) {
  if (!/^[\da-f-]{36}$/i.test(accountID)) throw new Error("Invalid Console account.");
  return encryptedStore(join(directory, `device-${accountID.toLowerCase()}.bin`), safeStorage,
    (value) => Boolean(value?.deviceID && value?.privateKey && value?.identity?.certificateDER));
}

function encryptedStore(file, safeStorage, validate) {
  async function available() {
    const encrypted = await safeStorage.isAsyncEncryptionAvailable();
    // With no Linux secret service, keep the session in memory only.
    return encrypted && (process.platform !== "linux" ||
      !["basic_text", "unknown"].includes(safeStorage.getSelectedStorageBackend()));
  }
  async function write(session) {
    if (!await available()) throw new Error("Secure storage is unavailable.");
    await mkdir(dirname(file), { recursive: true });
    const data = await safeStorage.encryptStringAsync(JSON.stringify(session));
    const temp = `${file}.tmp`;
    await writeFile(temp, data, { mode: 0o600 });
    await rename(temp, file);
  }
  return {
    async read() {
      const data = await readFile(file).catch((error) => {
        if (error.code === "ENOENT") return null;
        throw error;
      });
      if (!data) return null;
      if (!await available()) throw new Error("Unlock secure storage to use your Console device.");
      const decrypted = await safeStorage.decryptStringAsync(data);
      if (decrypted.isTemporarilyUnavailable) throw new Error("Secure storage is temporarily unavailable.");
      const session = JSON.parse(decrypted.result);
      if (!validate(session)) throw new Error("Could not read the saved Console identity.");
      if (decrypted.shouldReEncrypt) await write(session).catch(() => {});
      return session;
    },
    write,
    async clear() { await rm(file, { force: true }); }
  };
}
