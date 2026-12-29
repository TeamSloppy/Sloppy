import { execFileSync } from "node:child_process";
import { copyFile, mkdir, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { packager } from "@electron/packager";

const directory = fileURLToPath(new URL("../", import.meta.url));
const options = {
  dir: directory,
  name: "Sloppy",
  appBundleId: "team.sloppy.electron",
  out: join(directory, "out"),
  asar: true,
  overwrite: true,
  ignore: /^\/(out|test|scripts|Bridge|bin)(\/|$)/
};
if (process.env.ELECTRON_ZIP_DIR) options.electronZipDir = process.env.ELECTRON_ZIP_DIR;
if (["darwin", "linux"].includes(process.platform)) options.extraResource = [join(directory, "bin", "SloppyElectronBridge")];
if (process.platform === "darwin") options.extraResource.push(join(directory, "bin", "SloppyBackendInstaller"));

let temporary;
try {
  if (process.platform === "darwin") {
    temporary = await mkdtemp(join(tmpdir(), "sloppy-packaging-"));
    const iconset = join(temporary, "Sloppy.iconset");
    await mkdir(iconset);
    const source = join(directory, "dashboard", "app-icon.png");
    for (const size of [16, 32, 128, 256, 512]) {
      for (const scale of [1, 2]) {
        const name = `icon_${size}x${size}${scale === 2 ? "@2x" : ""}.png`;
        const destination = join(iconset, name);
        const pixels = size * scale;
        if (pixels === 1024) await copyFile(source, destination);
        else execFileSync("/usr/bin/sips", ["-z", String(pixels), String(pixels), source, "--out", destination]);
      }
    }
    options.icon = join(temporary, "Sloppy.icns");
    options.extendInfo = { NSMicrophoneUsageDescription: "Sloppy uses the microphone when you start voice input." };
    execFileSync("/usr/bin/iconutil", ["-c", "icns", iconset, "-o", options.icon]);
  }
  for (const output of await packager(options)) console.log(output);
} finally {
  if (temporary) await rm(temporary, { recursive: true, force: true });
}
