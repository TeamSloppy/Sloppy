"""Package prebuilt UI plugin files. Core must independently validate imports."""

import argparse
import json
from pathlib import Path
import re
import sys
from zipfile import ZIP_STORED, ZipFile, ZipInfo

MAX_BYTES = 2 * 1024 * 1024
MAX_FILES = 128
PATH = re.compile(r"[A-Za-z0-9_-][A-Za-z0-9._-]*(?:/[A-Za-z0-9_-][A-Za-z0-9._-]*)*", re.ASCII)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def collect(root):
    require(root.is_dir(), "package directory not found")
    require(not (root / "web").is_symlink() and (root / "web").is_dir(), "missing or invalid web directory")
    files = [root / "manifest.json"]
    readme = root / "README.md"
    if readme.exists() or readme.is_symlink():
        files.append(readme)
    files.extend(sorted((root / "web").rglob("*")))
    assets = {}
    seen = set()
    total = 0
    for path in files:
        name = path.relative_to(root).as_posix()
        require(len(name) <= 240 and PATH.fullmatch(name) and all(not part.endswith(".") for part in name.split("/")) and name.casefold() not in seen, f"invalid or duplicate path: {name}")
        seen.add(name.casefold())
        require(not path.is_symlink(), f"symbolic link: {name}")
        if path.is_dir() and name.startswith("web/"):
            continue
        require(path.is_file() and len(assets) < MAX_FILES, f"invalid file or too many files: {name}")
        with path.open("rb") as source:
            content = source.read(MAX_BYTES - total + 1)
        total += len(content)
        require(total <= MAX_BYTES, "package exceeds 2 MiB")
        assets[name] = content
    return assets


def validate(assets):
    require(len(assets["manifest.json"]) <= 16384, "manifest exceeds 16 KiB")
    manifest = json.loads(assets["manifest.json"])
    require(isinstance(manifest, dict), "manifest must be an object")
    require(type(manifest.get("manifestVersion")) is int and manifest["manifestVersion"] == 1, "expected manifestVersion 1")
    api = manifest["requires"]["pluginApi"]
    require(type(api) is int and api == 1, "expected pluginApi 1")
    require(re.fullmatch(r"[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*){2,}", manifest["id"]), "expected reverse-DNS plugin id")
    require(re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", manifest["version"]), "expected numeric major.minor.patch")
    for key, limit in (("name", 80), ("description", 500)):
        require(isinstance(manifest[key], str) and manifest[key].strip() and len(manifest[key].encode()) <= limit, f"invalid {key}")
    require(len(manifest["id"]) <= 120 and len(manifest["version"]) <= 40, "id or version too long")
    entry = manifest["panel"]["entry"]
    require(entry.startswith("web/") and entry.endswith(".html") and entry in assets, "panel entry must be an included HTML asset")
    permissions = {}
    require(isinstance(manifest["permissions"], list) and len(manifest["permissions"]) <= 24, "invalid permissions")
    for permission in manifest["permissions"]:
        capability = permission["capability"]
        require(capability in {"core.health.read", "background.schedule", "planner.items.read",
                               "planner.items.create", "planner.items.complete", "planner.items.reschedule",
                               "planner.reminders.read"} and capability not in permissions,
                f"unsupported or repeated capability: {capability}")
        require(type(permission["required"]) is bool and isinstance(permission["reason"], str)
                and permission["reason"].strip(), f"invalid permission: {capability}")
        permissions[capability] = permission
    jobs = manifest.get("background", {}).get("jobs", [])
    require(isinstance(jobs, list) and len(jobs) <= 1, "API v1 supports at most one background job")
    if jobs:
        job = jobs[0]
        require({"background.schedule", "core.health.read"} <= permissions.keys(), "health schedule requires both capabilities")
        require(isinstance(job["id"], str) and re.fullmatch(r"[a-z][a-z0-9-]{0,60}", job["id"]), "invalid job id")
        require(job["operation"] == "core.health.snapshot" and type(job["intervalSeconds"]) is int
                and 60 <= job["intervalSeconds"] <= 86400, "expected health snapshot interval between 60 and 86400 seconds")
    else:
        require("background.schedule" not in permissions, "missing background job")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        require(args.output.name.endswith(".sloppy-plugin.zip"), "expected .sloppy-plugin.zip output")
        require(not args.output.resolve().is_relative_to(args.directory.resolve()), "output must be outside of package directory")
        assets = collect(args.directory)
        validate(assets)
        size = 22 + sum(len(content) + 76 + 2 * len(path) for path, content in assets.items())
        require(size <= MAX_BYTES, "ZIP including headers exceeds 2 MiB")
        with ZipFile(args.output, "x", compression=ZIP_STORED) as archive:
            for path, content in sorted(assets.items()):
                entry = ZipInfo(path)
                entry.create_system = 3
                entry.external_attr = 0o100644 << 16
                archive.writestr(entry, content)
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        print(f"Cannot package plugin: {error}", file=sys.stderr)
        return 1
    print(args.output)
    return 0


if __name__ == "__main__":
    sys.exit(main())
