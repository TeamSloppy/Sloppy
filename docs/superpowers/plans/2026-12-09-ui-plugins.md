# Sloppy UI Plugins Implementation Plan

> **For agentic workers:** execute each slice separately and keep the rendering gate closed until both hosts have verified the isolation boundary.

**Goal:** Distribute one Server Status ZIP across both hosts and keep the snapshot fresh without UI clients.

**Architecture:** Core validates and stores the archive, grants and scheduled snapshot. Hosts manage the installation and display sanitized health data. Rendering third-party browser content is a separate acceptance gate, not implied by a successful ZIP import.

**Tech Stack:** Swift, SwiftUI, React/Vite, plain HTML/CSS/JavaScript, Python stdlib ZIP tooling.

- [ ] Core: `Sources/sloppy/UIPlugins/`, `Sources/sloppy/Gateway/Routers/UIPluginsAPIRouter.swift`; verify `swift test --filter UIPluginRegistryTests`, and exercise real preview, explicit activation, export, restart, scheduled tick and grant revocation without UI clients.
- [ ] Host UI: `ClientNative/Sources/SloppyClient/Workspace/Web/` and `Dashboard/src/features/ui-plugins/`; verify import and consent, stale and fresh snapshots, revocation and byte-identical download. Run `swift build --product SloppyClient` from ClientNative, and `npm run typecheck`, `npm run build`, `node scripts/uiPluginsTest.mjs` from Dashboard.
- [ ] Authoring: `Examples/UIPlugins/ServerStatus/`, `scripts/ui-plugins/`, bundled `ui-plugin-authoring`; verify `python3 -m unittest discover -s scripts/ui-plugins`, successful ZIP integrity, preview on mock data and no installation as a packaging side effect.
- [ ] Active rendering: prove network and navigation isolation for every frame before enabling imported code. Verify denied paths, no credentials in content, document-bound bridge messages, and the same ZIP in both live clients. The trusted health display is not a substitute for this gate.

Trust model: [ADR 0015](../../architecture/adr/0015-ui-plugin-trust-boundary.md).
