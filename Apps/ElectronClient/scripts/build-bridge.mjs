import { copyFile, mkdir, stat } from "node:fs/promises";
import { execFileSync } from "node:child_process";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const project = fileURLToPath(new URL("../Bridge/", import.meta.url));
const bin = fileURLToPath(new URL("../bin/", import.meta.url));
await mkdir(bin, { recursive: true });

if (["darwin", "linux"].includes(process.platform)) {
  const name = "SloppyElectronBridge";
  const args = ["build", "--package-path", project, "-c", "release", "-j", "4"];
  execFileSync("swift", [...args, "--product", name], { stdio: "inherit" });
  const dir = execFileSync("swift", [...args, "--show-bin-path"], { encoding: "utf8" }).trim();
  await copyFile(join(dir, name), join(bin, name));
}

if (process.platform === "darwin") {
  const helper = join(bin, "SloppyBackendInstaller");
  const sources = [join(project, "installer/Install.swift"),
    join(project, "../../../ClientNative/Sources/SloppyClientCore/BackendInstallation.swift")];
  const previous = await stat(helper).catch(() => null);
  if (!previous || (await Promise.all(sources.map(file => stat(file)))).some(file => file.mtimeMs > previous.mtimeMs)) {
    execFileSync("swiftc", ["-parse-as-library", "-O", ...sources, "-o", helper], { stdio: "inherit" });
  }
}
