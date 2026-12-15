# UI plugin packages (v1)

The reference [Server Status package](https://github.com/TeamSloppy/Sloppy/blob/main/Examples/UIPlugins/ServerStatus/README.md) contains a root `manifest.json`, optional `README.md`, and self-contained `web/` assets. Build it on a machine with Python 3.9 or later:

```sh
python3 scripts/ui-plugins/package.py Examples/UIPlugins/ServerStatus /tmp/server-status.sloppy-plugin.zip
unzip -t /tmp/server-status.sloppy-plugin.zip
```

This produces a bundle, not an installed plugin. The v1 ZIP profile uses STORED regular-file entries, no directory entries, at most 128 files, and at most 2 MiB including ZIP headers. For host installation, refer to the capabilities supported by the running Core and connected client. Keep all data, credentials, and runtime state out of the web tree.

The target host bridge transports `health.get` and `health.refresh` requests (`sloppy.plugin.request` with a request `id` and `method`), and correlates `sloppy.plugin.response` by the same `id`. Successful replies contain `stale` and an optional `snapshot` with `status`, `version` and `updatedAt` (ISO 8601) in `result`. `sloppy.plugin.theme` carries theme roles `bg`, `fg`, `muted`, `border` and `accent` as six-digit hex colors. Neither browsing a web file directly nor packaging it enables the bridge.

`core.health.read` permits a small Core status snapshot. `background.schedule` permits the manifest's `core.health.snapshot` operation only when health access is also granted. Opt-in background updates are owned by Core, not the web page. The archive never carries grants. Direct network access, memory, computer input, files, shell and publishing permissions are not part of v1.

Use the `sloppy/ui-plugin-authoring` skill to decide whether to offer a ZIP, build it from the reference, and hand it back without installing or publishing it.

## Current host support

In ClientNative on macOS and in Dashboard, import the reference ZIP, grant **Read Core health**, and choose **Open web panel**. On Dashboard, use HTTPS or localhost (required for Web Crypto). Both hosts verify the exact reviewed Server Status 0.1.0 entry, stylesheet, and script by SHA-256 before opening the panel. Package metadata alone does not grant execution. Changed assets and other packages cannot run; the host-rendered Core snapshot remains available where permitted. The panel only requests health read and refresh; background refresh remains a separate opt-in Core job.

| Capability | v1 status | Intended scope |
| --- | --- | --- |
| `core.health.read` | Supported | Connected Core snapshot only |
| `background.schedule` | Supported, opt-in | Manifest's declared health snapshot job only |
| `network.http` | Not supported | Future broker with explicit HTTPS targets |
| `computer.capture`, `computer.input` | Not supported | Separate, foreground grants for a selected target |
| `memory.read`, `reviews.read` | Not supported | Selected agent, project, or repository only |
| Workspace files, shell, direct Core API | Not supported | No inherited agent privileges |

## Personal planner broker (trusted host only)

A trusted host can use the typed routes below under `/v1/ui-plugins/:id/planner`. Each call resolves the authenticated installation owner, requires the package to declare the exact capability, and checks its current grant. No `ownerId` or project override is accepted. A grant authorizes only this Core's one personal list. The sandboxed web panel cannot call these routes and the existing health bridge does not dispatch them. Packages still require independent host review before executing HTML or JavaScript.

| Capability | Method and suffix | Typed payload |
| --- | --- | --- |
| `planner.items.read` | `GET /items` | — |
| `planner.items.create` | `POST /items` | `{"title":"Draft agenda"}`; always unscheduled |
| `planner.items.complete` | `POST /items/:itemId/completion` | `{"revision":1,"completed":true}` |
| `planner.items.reschedule` | `POST /items/:itemId/slot` | `{"revision":1,"slot":{"start":"2026-12-15T13:00:00Z","end":"2026-12-15T13:30:00Z","timeZone":"Europe/Berlin"}}`; `null` removes a slot |
| `planner.reminders.read` | `GET /reminders` | —; read durable reminders, not send a notification |

For a read-only host integration, declare only `planner.items.read` with a clear reason. Once the owner grants it, call `GET /items` and display only the returned records. Without the grant or after revocation, the same request returns `403`; another owner's installation returns `404`. The repository test `UIPluginRegistryTests.plannerCapabilitiesRequireSpecificCurrentOwnerGrant` demonstrates the grant boundary with an in-memory archive and temporary store. Completing or rescheduling a task can cancel its obsolete reminder; no arbitrary reminder scheduling, external push, network, shell or file access is exposed.
