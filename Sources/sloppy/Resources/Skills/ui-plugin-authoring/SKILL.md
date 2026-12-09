---
name: ui-plugin-authoring
description: Propose and package a reusable Sloppy side-panel web plugin instead of a one-off chat visual when the user needs recurring refresh, repeat access, or sharing.
userInvocable: true
allowedTools:
  - files.list
  - files.read
  - files.write
  - runtime.exec
  - artifacts.web.create
---

# UI Plugin Authoring

- Keep a one-off analysis, chart, or report as a chat visual. For a tool the user will reopen, refresh, or share, offer to build a Sloppy UI plugin and wait for approval unless the user already requested one.
- Read `docs/guides/ui-plugins.md`, the `Examples/UIPlugins/ServerStatus` reference package, and the target host's supported API before proposing integration. If sources or integration are unavailable, explain what can be packaged and what cannot be run.
- State the data sources, minimum capabilities, and whether a Core job is necessary. For API v1 only `core.health.read` and `background.schedule` are in scope. Never substitute arbitrary HTTP, agents' tools, shell, or Computer Use for a missing API.
- Use the reference stylesheet and host theme roles; preview narrow and wide layouts on synthetic data. Keep assets local. Package only compiled web assets, the manifest and optional README. Never include credentials, user data or environment files.
- Run the repository's `scripts/ui-plugins/package.py` and the ZIP integrity check. Hand back the actual archive, the permissions it requests, and a clear statement about what was tested. Do not claim host verification on the strength of a preview alone.
- Creation is not authorization to install, grant rights, enable jobs, or publish. Unavailable capabilities remain unavailable even if a manifest asks for them.
