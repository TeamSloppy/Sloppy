# ADR 0014: Separate Kanban execution from publication

Status: Accepted for the initial pilot; later stages not implemented by this record.

## Context

Sloppy has separate Ready pickup and Autopilot backlog planning paths. A task in a worktree could receive a mandatory commit instruction even when the task itself prohibited committing (SLOPPY-10). The existing approval path can also merge a task branch, so it cannot be used as a review-only verdict without checking its side effects.

## Decision

- Reuse the existing Kanban lifecycle and Autopilot scheduler. Pilot in one project with one worker slot and explicit opt-in cards.
- A worktree isolates changes; it does not authorize or require commits. The worker objective must honor task restrictions and existing runtime permissions; a diff and actual verification evidence can be handed off without a commit. Do not infer permissions by parsing free-text descriptions.
- Use typed reasons for eligibility, waiting and failures. Preserve run history, cap retries, and make dispatch and recovery idempotent.
- Review is separate from publication. Pilot review must not use a path that merges, pushes or deploys. Preserve the checkout/evidence needed to review uncommitted changes. External publication needs a separate policy and is out of pilot scope.

## Alternatives and consequences

Mandating commits makes branch-based review convenient but forces permissions unnecessarily and blocks diff-only work. Creating another dispatcher duplicates ownership and recovery logic. Keeping one execution system requires explicit verification of diff retention, review side effects, and restart behavior before widening the pilot.

## Opt-in queue pilot (SLOPPY-13)

- `POST /v1/projects/{projectId}/tasks/{taskId}/queue` takes `{"intent":"execute"}` for a backlog or Ready execution card, or `{"intent":"decompose"}` for a backlog root goal. The response is `202` with the persisted attempt. Repeating the same opt-in returns the existing attempt, including after reload. `GET` on the same path reports the phase, typed waiting/blocking reason, explanatory message, and child or clarification IDs. No implicit pickup is enabled by invoking the route.
- The Core workspace admits one opt-in goal at a time. It uses the existing Visor and Kanban maintenance ticks and the existing Ready dispatcher; a project already running an ordinary worker must free its slot. Other projects' ordinary Ready pickup is unchanged. For the pilot, disable legacy Autopilot and automatic review approval in the participating project. Stage/team, swarm, workflow-owned and remote-node cards are outside the pilot.
- The executable actor route must resolve to an existing agent and all runnable children use that same executor. Existing direct children are reused. The planner can return a bounded DAG or a typed clarification; missing, archived and cyclic dependencies block structural validation. An edge releases only after the referenced task is `done`, not when it reaches review. The dependency list reflects order, not file sharing between task worktrees.
- Use the existing clarification answer endpoint. Planning consumes the durable answer without starting a new queue attempt. An active worker reads the answer and continues in its existing worker session; no Ready dispatch is issued. An interrupted worker is not replayed automatically. The attempt log is stored atomically under the Core workspace's `.sloppy/kanban-queue.json` independently of card transitions.
- The queue does not approve, merge, or push. Direct execution ends at verified completion or review handoff. A DAG waits for human confirmation of each review card before releasing dependents. For a review-only pilot, confirm with a status update and verification note, **not** the merge-capable Approve action. Failed attempts retain their logs and are not automatically restarted; use a new explicit card for a new attempt.

## Independent review pilot (SLOPPY-14)

- Use a disposable local Git repository and a native executor with local file and verification tools. Keep legacy Autopilot, automatic approval and external task sync off; enable worktree review and configure a **different native agent** in `autopilotSettings.reviewerAgentId`. This uses the existing opt-in endpoint. Unconfigured non-repository cards retain the original manual handoff.
- The reviewer receives the actual task worktree patch relative to the pinned base revision, plus verification collected from the executor's tool events. The reviewer uses its own model selection in a tool-free session. The queue stores the reviewer identity, patch digest and typed verdict. Approval with no successful, runtime-recorded verification is blocked. A missing, oversized or non-text patch is escalated rather than silently truncated.
- Approval advances the board to Done and may release dependencies, but **does not** merge or remove the worktree. The legacy Approve/Reject routes are disabled for pilot cards. The executor must not merge, push, deploy or publish; use only a local checkout without remotes or deployment credentials for the pilot.
- The same queue run keeps a journal of execution reservations and review requests. The queue persists the worker ID before launch and consumes only its matching durable terminal event. On restart a known terminal result is reconciled; an in-flight execution or review with no durable result is blocked rather than repeated. Read a blocker and attempt history from the existing `GET .../queue` endpoint. Repeated `POST` returns the existing run.
- At most one execution retry per card is allowed for a typed retryable provider failure **before any tool calls**; at most one repair is allowed for `changes_requested`. The same task checkout and base revision are reused. The reviewer makes at most one retry per submission after a known connection establishment failure. An unknown external action, invalid verdict, second request for changes or exhausted retry requires a human to inspect the retained checkout and logs, reconcile side effects, and create a fresh opt-in card if appropriate.
