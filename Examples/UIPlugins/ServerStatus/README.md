# Server Status

Reference Sloppy UI plugin package, Plugin API v1. The web panel requests the connected Core's status and supports a manual refresh. Optional background refresh is performed by Core, never by this web app. No network, workspace or computer-control permissions are requested.

This directory is package input: `manifest.json` and `web/` are the runtime files. Build a ZIP with `python3 scripts/ui-plugins/package.py Examples/UIPlugins/ServerStatus /tmp/server-status.sloppy-plugin.zip` from the repository root. Opening `web/index.html` outside the Sloppy plugin host does not connect to Core.
