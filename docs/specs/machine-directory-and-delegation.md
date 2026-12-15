# Machine directory and chat delegation

**Status** — Planned · 2026-12-10

The Sloppy client shows one list of accessible Core instances after Cloud sign-in. Each Core has one row even when it is reachable through both `localhost:25101` and Cloud Relay. In chat, `$` offers the machines to which the Core that owns the conversation can delegate work for the current project and agent.

## 1. Merge the machine directories

- Load saved Self-hosted servers, local Mesh topology, and the Cloud directory independently. A refresh updates the entries contributed by that source. Cloud sign-in loads its directory while the current chat stays open.
- Preserve the selected Core across directory refreshes and restore it on launch when accessible. Cloud sign-out removes Cloud access from the list. A Core with an independently authorized Self-hosted connection stays available.

## 2. Show one row per verified Core

- Merge a direct endpoint and a Cloud Relay binding after verifying that they identify the same Core. Use a stable Core identity backed by verified pairing or cryptographic proof. A hostname, address, or display name alone cannot establish that identity.
- Keep direct and Relay routes on the same row. The open chat keeps its Core identity when the route changes. A direct route used for Cloud access must enforce the same authorization scope. An explicitly paired Self-hosted connection retains its own authorization context.
- Resolve loopback on the device running the client. A Core that runs on a different device can use an independently verified LAN endpoint or Relay. Automatic LAN discovery and route switching can follow once identity and authorization are in place.

## 3. Scope `$` to the Core that owns the chat

- Request suggestions from the conversation's Core for the current project and agent. Offer a target only when the relevant executor is enabled and the target is reachable, supports the required capabilities, and is authorized for the project, agent, and coordinating Core.
- Exclude the conversation's own Core. A Core on the same physical device as the client can be a target when another Core owns the conversation and the receiving Core is eligible.
- Recheck eligibility when dispatching. If the selected target becomes unavailable or loses access, report the reason and keep the requested target. Do not silently run the task locally.
- Gate availability on actual executor support. The current general Long Chat remote worker path returns `remote_execution_unsupported`. Use the [distributed task execution design](distributed-task-execution.md) for dispatch and receiving-side authorization.

## Acceptance criteria

| Scenario | Expected behavior |
| --- | --- |
| Sign into Cloud from a chat on `localhost:25101` | Cloud instances appear in the machine list and the local chat remains open. Refreshing either directory preserves the other source's entries. |
| The same Core is verified through loopback and Relay | The client shows one row and preserves the chat when the route changes. A different Core with the same name stays separate. |
| The client runs on A and the chat belongs to Core B | `$` can offer A if B can delegate the task to A. In a chat owned by A, `$` omits A itself. |
| A machine appears in Cloud but is unavailable for delegation | `$` omits it if it is unreachable, the executor is unsupported, the required capability is missing, or access is denied. |
| A target loses access after selection | Dispatch fails with a target-specific error and starts no local worker. |
