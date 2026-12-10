# ADR 0015: Keep UI plugin execution outside Core's trust boundary

- Status: Accepted design; host integration requires verification
- Date: 2026-12-09

## Context

One portable ZIP should extend ClientNative and Dashboard, and opt-in updates must outlive both clients. Existing Swift/Node Core plugins and hidden client web views do not provide the right security or lifecycle boundary for shared UI bundles.

## Decision

Treat imported code as untrusted. Installation previews metadata without executing it; activation binds grants to the authenticated owner, installation and validated package. Bridge calls are typed and checked by Core. Web code executes only in an isolated client surface with no direct network or access to privileged origins, credentials, other installations or runtime tools. Never serve active untrusted assets as privileged Dashboard documents. Hosts must bind messages to the current panel document and invalidate that binding on navigation or dismissal.

Core executes predefined, bounded snapshot operations with their own permission checks; it never runs background code from the bundle. Keep schedule, snapshots and grants outside the exported archive. Internet, file, and computer capabilities are unavailable in v1 pending separate security designs.

## Consequences

The first release can prove durable background updates with Server Status but cannot act as a general-purpose automation system. Client and Dashboard host isolation need separate integration tests; package validation is not evidence that sandboxing is effective.

### First-party renderer rollout

Only the reviewed Server Status 0.1.0 web asset set can run. Both hosts pin its exact paths and SHA-256 hashes, never a publisher claim or a checksum provided by the archive. Dashboard uses an opaque, CSP-restricted iframe with document-scoped reply ports; ClientNative uses a nonpersistent WKWebView with a fixed shell and a sandboxed child. This is not a network-isolation guarantee for arbitrary JavaScript. Other packages remain data only until a separate execution boundary has been designed and verified.
