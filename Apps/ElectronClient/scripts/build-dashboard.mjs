import { spawnSync } from "node:child_process";
import { copyFile } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const dashboard = fileURLToPath(new URL("../../../Dashboard/", import.meta.url));
const output = fileURLToPath(new URL("../dashboard/", import.meta.url));
const result = spawnSync(process.execPath, [
  "./node_modules/vite/bin/vite.js", "build", "--outDir", output, "--emptyOutDir"
], { cwd: dashboard, stdio: "inherit" });

if (result.error) {
  console.error(result.error.message);
}
process.exitCode = result.status ?? 1;
if (result.status === 0) {
  const icon = new URL("../../../Assets/sloppy_icon Exports/sloppy_icon-iOS-Default-1024x1024@1x.png", import.meta.url);
  await copyFile(icon, join(output, "app-icon.png"));
  await copyFile(join(dashboard, "src/features/work/desktopField.js"), join(output, "desktopField.js"));
}
