# 0016 — Keep the personal planner in Core

- **Status:** Accepted
- **Date:** 2026-12-11

## Context

Work needs a personal checklist and time blocks distinct from Browse, project Kanban, and agent schedules. The client may be closed when a block ends. A shared system notification stream cannot safely carry personal task data.

## Decision

Use one Core task per checklist item and time block, keyed by authenticated principal in the Core workspace. A slot has two absolute instants and its IANA time zone; list presentation uses the device day, and editing uses the slot's original zone. The same row moves into or out of the unscheduled inbox. Writes carry revision checks to avoid overwriting newer edits. A `planner:<uuid>` reference is resolved only within the current owner's planner.

A single Core actor writes a versioned atomic file in a private directory. The lifecycle runner reconciles at startup and every five seconds when running. One overdue reminder per active slot is committed with its deduplication marker; completion, removing a slot, or changing either instant clears its visible reminder. A title/zone-label change alone does not reset delivery. A reminder is an owner-scoped durable in-app record, not APNs, a macOS notification, or an agent job. The existing system notification stream is instance-wide and transient, so it is not used to distribute personal data.

Only explicitly enabled `planner.read` and `planner.create` tools may run during an authenticated, non-project personal long-chat turn. The owner is stamped by the HTTP ingress independently of payload and checked against the turn and conversation. Peer, worker, project, autonomous goal and system turns are not granted access. No planner content is injected into prompts. No agent completion or polling operation exists.

Plugin host routes use the same actor. The authenticated installation owner and stored grants, never web content, determine scope. Read, unscheduled create, complete, reschedule and read reminders are distinct capabilities. The HTML/JS review and isolation rules remain independent from capability grants. This change does not add a generic WebView/iframe dispatch surface or planner background job.

## Consequences

- Core can persist overdue reminders without ClientNative running. A running client shows them in Today, not as OS notifications.
- Files are scoped to one writer per Core workspace. This is not a shared database for clustered Core processes.
- There is one personal list per owner per Core; no shared or delegated personal lists, project task integration or calendar sync.
- Hosts must explicitly map reviewed UI to the typed broker; an imported ZIP or manifest grant does not make planner methods available to JavaScript.
