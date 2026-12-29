const project = "TeamSloppy/Sloppy";
export const releasesURL = "https://github.com/" + project + "/releases";
const endpoint = "https://api.github.com/repos/" + project + "/releases?per_page=30";
const stableVersion = /^v?(\d+)\.(\d+)\.(\d+)$/;

function compare(a, b) {
  const versions = [a, b].map(version => version.split(".").map(Number));
  for (const index of [0, 1, 2]) {
    const delta = versions[0][index] - versions[1][index];
    if (delta) return delta;
  }
  return 0;
}

// A Core release or a ClientNative DMG is never an Electron update. Link to the
// project's release page and leave downloading and installing to the user.
export async function desktopUpdate(current, fetcher, platform = process.platform, arch = process.arch) {
  const response = await fetcher(endpoint, {
    headers: { accept: "application/vnd.github+json" }, credentials: "omit", redirect: "error",
    signal: AbortSignal.timeout(12000)
  });
  if (!response.ok) throw new Error("Unable to check Sloppy releases.");
  const entries = await response.json();
  if (!Array.isArray(entries)) throw new Error("Unexpected release list.");
  const prefix = "sloppy-electron-" + platform + "-" + arch;
  const suffixes = platform === "darwin" ? [".dmg", ".zip"] : platform === "win32" ? [".exe", ".zip"] : [".appimage", ".tar.gz", ".zip"];
  const matches = [];
  for (const release of entries) {
    const tag = stableVersion.exec(String(release.tag_name || ""));
    if (!tag || release.draft || release.prerelease || !Array.isArray(release.assets)) continue;
    const version = tag.slice(1).join(".");
    if (release.assets.some(item => suffixes.some(suffix => [prefix + suffix, prefix + "-" + version + suffix]
      .includes(String(item.name).toLowerCase())))) matches.push(version);
  }
  const latest = matches.sort(compare).at(-1) || null;
  return { current, latest, available: Boolean(latest && compare(latest, current) > 0) };
}
