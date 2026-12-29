# Autonomous project execution

## Expected behavior

Ready work and dependency changes wake the project dispatcher. The periodic sweep repairs missed notifications. Users can pause pickup, choose agents and require review. Existing initiatives keep their manual lifecycle unless the user explicitly enables goal pursuit. A crash must preserve queued work and the ability to inspect and stop surviving managed commands.

## Acceptance criteria

1. Repeated notifications and startup recovery create at most one worker for the same claim. A waiting ticket does not consume an execution slot ahead of a higher-priority eligible ticket. Dependency completion can release work without a bulletin or a timer tick.
2. Among otherwise eligible agents, prefer an idle agent and enforce configured limits. Preserve explicit assignments, workflow ownership, project limits, route restrictions, pickup rules, pauses and emergency stops.
3. Persist launch intent before dispatch. Recover pending work on restart. Reconcile recorded results. Surface ambiguous side effects for review instead of blindly rerunning them. Never reclaim a parent that is tracking its children as a missing worker.
4. A managed background command keeps its identity, bounded output and exit status across an abrupt Core restart. A new Core can wait for and stop that command. Never send a signal based solely on a saved PID. Explicit cleanup still terminates owned commands.
5. An opted-in initiative advances toward its success criteria using structured decisions and evidence from completed tasks. Preserve initiative links, prevent duplicate steps and stop on missing input, exhausted budget or explicit pause. Only confirm completion with evidence.
6. Compare the same deterministic workloads before and after the change. Track agent distribution, unnecessary model calls, premature claims, duplicate execution and recovery of work. Verify cold recovery with real storage and a real subprocess. Document the limits of these measurements.
7. When a workflow asks for input, the first durable snapshot showing a human wait must include the waiting step and the unresolved action, including in child and parallel workflows. Reproduce by polling a child run until it first reports `waitingForHuman`, reading its action immediately and resolving it after a restart. Separate saves previously exposed a wait with no action.
8. A Windows agent must be able to read a large diff on a small machine. With four CPUs available to the test process and Git configured for CRLF checkout, `gitWorktreeLargeDiffCompletesAndTruncatesConcurrentRequests` stalled on 16 simultaneous reads. Each request must finish within its timeout. Drain both output streams concurrently, preserve byte counts when truncating, and let cancellation and deadlines run even when the child keeps writing.
8. With one project slot occupied, move two independent root tasks to Ready. They must wait there until the active worker exits. Previously, capacity pressure returned them to Backlog and sent both to the planner for decomposition. Release the slot and verify the original tasks start in priority order, one at a time, without a new plan. Autopilot children still follow their parent's release rules.

## Using the feature

In the Dashboard, open **Project settings → Workers**. Enable **Automatic task pickup** for ready work. To plan from backlog or pursue a goal, also enable **Project Autopilot** and select a default agent. Configure the project's parallelism and **Concurrent tasks per agent**. A blank limit inherits project capacity. Zero stops new assignments to that agent in this project. A worker keeps its slot until its terminal event.

Under **Initiatives → New Initiative**, enter the goal, constraints and one testable success metric per line. Enable **Run autonomously**. The default budget is three planning steps, configurable from one to ten. Each step may contain subtasks and multiple model calls. Token use and wall time depend on the work inside each step. Pause prevents new goal work. Use the existing emergency stop to cancel active project work.

Each autonomous step uses the existing project planner, model, tools and review policy. The evaluator receives bounded reports from the latest runs of linked tasks. A structured `next` decision can add one step. An `achieved` decision must reference stored report IDs for every metric. Core resolves task links from those reports. A link proves which evidence the evaluator used. Check the underlying work independently for high-consequence outcomes. Missing evidence, an invalid reply, a duplicate proposal or an exhausted budget creates a decision for the user. An answer can resume the goal. Increase the budget before authorizing more steps at the limit.

If an executor stops with an uncertain result, open **Inspect task** from the blocked initiative. Check saved results and any surviving processes. Confirm completion only after checking the work, or move the task to **Ready** when repeating it is safe. Resuming the same task does not consume another goal step. Manually requeueing an active worker retires the previous run first. Until that stop is confirmed, the replacement stays blocked.

The existing API accepts `autopilotSettings.agentTaskLimits` keyed by agent ID. An initiative opts in with metadata `sloppy.goalMode` set to `enabled` or `paused` and an optional `sloppy.goalStepLimit` string. The service maintains `sloppy.goalStepsUsed`, `sloppy.goalCitations` and `sloppy.goalBlockedTaskID`. Existing initiatives without a mode retain their manual lifecycle.

## Scheduling and recovery

Ready work, dependency completion, review decisions and changes to worker settings wake the dispatcher. It sorts eligible tasks by priority, respects dependency and pickup rules, and coalesces overlapping notifications. Explicit routes and assignments take priority. Within an eligible pool it prefers agents with fewer active tasks. A project default takes priority over unrelated workspace agents. Scheduled maintenance can repair missed notifications. Ready transitions no longer generate a separate Visor bulletin. Explicit and scheduled bulletins still run.

The persisted task records form the queue. SQLite serializes conditional project writes. A goal step and its budget update share one transaction. Reopening the same workspace triggers recovery even with `--no-bootstrap-bulletin`.

| State when Core stopped | Recovery |
| --- | --- |
| Ready or reserved before execution | Keep queued or release the unstarted reservation. Resume pending reviews with the same reviewer. |
| Recorded terminal worker event | Reconcile the matching worker ID and ignore late, superseded events. |
| Executing worker with no terminal result | Block for inspection. Check saved results and managed commands before manually returning to Ready. |
| Queued chat goal continuation | Recover the stable message ID. A changed or paused goal invalidates an obsolete continuation. |
| Interrupted chat goal delivery | Pause and surface the interruption for inspection. |
| Managed background command | Reconnect using the session and process ID, retain the PID and exit status, and allow stop through the original supervisor. |
| Missing supervisor heartbeat for more than 30 seconds | Report unknown outcome. Never send a signal using a saved PID alone. |

Managed `runtime.process` commands and commands owned by Launch run under a separate supervisor. A private request pipe carries arguments and environment. Receipts under `runtime/processes` store the command name, working directory, timestamps, identifiers and exit status. Arguments are unavailable after restart. A command with output capture enabled also stores a bounded output tail. Treat the workspace as private because command output can contain sensitive data.

Normal session cleanup stops its commands. Commands started in a project worker also record the project and task IDs. **Emergency Stop** can reach those supervisors after restarting Core, including when the original session is gone. It leaves other projects and unrelated sessions alone. Launch has its own stop control.

Recovery covers a Core crash on the same host and workspace. It does not preserve in-memory model requests, arbitrary terminal sessions, detached descendants or processes across a machine reboot. An interrupted multistep build requires inspection before later commands can run.

## Observed results

### Windows review queue

On Windows a task requiring a local review checkout stopped before the first worker ran. The quota check tried to run `/usr/bin/du` and failed with Cocoa error 3584. Reproduce with `kanbanAutopilotReviewRetriesAndRepairsWithoutPublishing` and `kanbanReadyPilotHandsOffVerifiedChangesWithoutAutopilotOrCommit`. Core must count nested and hidden files, avoid following links into other directories and keep enforcing the configured limit before and after creating a checkout.

The Windows API test measured 16,384 bytes under a hidden directory. Adding links to an external directory and back to the worktree root left the total unchanged. Deleting the test file returned usage to zero. The cleanup test also checks that active, unmerged and dirty checkouts survive.

When running the Git suite under load, the last review had been approved when the original eight-second test deadline elapsed. The two tests with multiple real Git operations now allow thirty seconds and exit as soon as the terminal state arrives. The tests still require the same attempts, review results and checkout contents.

### Transaction compatibility

The Swift 6.2 Linux build rejected the SQLite handle passed to the transaction helper and captured by its closure. The connection must stay inside the store actor for the entire synchronous transaction. Both a failed compare-and-swap and a failed write must roll back without updating the fallback cache. Check the Swift 6.2 build as well as the project dispatch and goal recovery tests.

### Release build regression

On Linux with Swift 6.3.2, the release binary reproducibly exited with SIGSEGV on the first project worker in `scripts/check-autonomy.py`. LLDB stopped in `swift_task_localValuePush` in `RuntimeSystem.postMessage`, then in the progress binding in `respondInline`. A standalone optimized Swift program reproduced the crash when binding an optional asynchronous callback directly. Storing that callback in a named struct delivered the progress event and exited successfully.

The response methods now pass an immutable turn context through each retry. The provider receives a scoped `ModelStreamActivity` value. The worker must reach its first tool call with its own start hook, recovery flag and steering callback. Run the HTTP checks with a release binary as well as a debug one.

With Swift 6.3.2 the original `fb82b215` release also failed on the positive control. That crash is excluded from the pickup comparison. The corrected Linux release passed all four crash trials described below.

### Pausing and resuming pickup

Five paired runs used the Linux debug builds of `fb82b215` and `e498443f` (the merge of #84), Swift 6.3.2, local SQLite and a deterministic loopback model. Each pair used a fresh workspace, upgraded it between versions and compared equal time windows. Each run first completed one control task, then queued three tasks while pickup was paused. After enabling pickup the script allowed ten seconds for those three tasks. It checked the exported JSON against the input independently of the model and the task status.

| Observed across five pairs | Before | After |
| --- | ---: | ---: |
| Control files verified | 5/5 | 5/5 |
| Files verified after enabling pickup | 0/15 | 15/15 |
| First worker within five seconds of Ready | 5/20 | 20/20 |
| Ready to Done without a user status change | 5/20 | 20/20 |
| Done without a user status change among started tasks | 5/5 | 20/20 |
| Tasks with multiple workers | 0 | 0 |

Including every Ready task exposed a **75 percentage point** completion difference. Looking only at work that found a worker gave 100% in both versions. This fixture measures queue pickup and correct file output under a fixed policy. Model quality, cost and the time a user saves on a live project require separate observations.

The Linux CI check also compares the release executable with itself. This control caught a short observation window when the first build processed the entire batch in less than five seconds. The script now waits for five seconds of history after the last Ready transition in each window and checks that both runs counted all four tasks.

### Dispatcher comparison

The baseline and the updated dispatcher ran the same fixtures on Linux under WSL. The dependency test uses a real SQLite store and holds each worker at its first turn. The five-second window starts just before completing the prerequisite. No maintenance tick or manual dispatch occurs during the test.

| Workload | Baseline `e7195f4c` | Updated dispatcher |
| --- | --- | --- |
| Ten dependents started within five seconds, five trials | 0 of 10 each time | 10 of 10 each time, 10 distinct workers |
| Twelve routing decisions across three equally eligible agents | 12 / 0 / 0 | 4 / 4 / 4 |
| Maintenance with a tracking parent and one lost worker | Both reclaimed | Only the lost worker reclaimed |
| Children retaining the initiative ID after planning | 0 of 2 | 2 of 2 |
| Additional memory bulletins during one Ready dispatch | 1 | 0 |
| Querying a live managed command after killing Core | `process_not_found` | Same process ID, PID and start time |

Five paired runs alternated the baseline with the updated dispatcher on the same host. The median time to start all ten workers was **486 ms** (range 485–502 ms). The baseline reached the observation limit in all five runs. This measures the reaction to a dependency change. It gives no estimate of the time the original periodic sweep would take to pick up the work.

Twenty repetitions of six concurrency and recovery tests passed on Linux. Each repetition included 32 notifications for one ticket, 12 concurrent completions, per-agent limits with a released slot, concurrent first-step proposals, pause during evaluation and a cold SQLite restart.

### Crash tests

The HTTP check ran four times on Windows (debug) and four times on Linux (release). Each run used a new workspace, two random input rows and a deterministic local model. A separate check compared both exported files to the inputs.

| Crash point | Trials | Observed behavior |
| --- | --- | --- |
| Second plan still pending | 6 | All six goals resumed and completed without a user status change. |
| Second result saved, worker finish still pending | 2 | Both goals stopped for inspection. Confirming the saved result allowed evaluation without another worker. |

Each of the 16 tasks had one worker. All eight primary commands kept their process ID, PID and start time. The time from killing Core to reading the live command's status ranged from 0.51 to 1.58 seconds on this host. In the two interrupted-worker runs a second command exited while Core was down and a third responded to a project emergency stop after restart. Linux also verified captured output across the crash.

These trials check persistence and sequencing. They cannot establish how often a model solves a real task or how much the work costs.

### Journal ordering regression

When the system clock moved backward between two steps sharing a worker session, the next answer could appear before the saved event cursor. Reproduce by appending a start marker, then a completed status with a timestamp one second earlier. Full reads, cached reads, paginated reads and the current status must agree that completion follows the marker, including after reopening the worker journal. Chat history still displays backfilled messages chronologically.

### Independent decisions

Resolving T-1 used to close three questions when one belonged to T-1, another belonged to T-10 and a third mentioned T-1 in a release decision. A task state change now resolves only decisions with a matching stored task ID. Other open decisions continue to block autonomous work after restart. Unlinked decisions from older workspaces require an explicit answer.

### Stop and resume boundaries

Start managed commands in two project workers and restart Core so the original in-memory session registrations are gone. Emergency Stop must still stop commands belonging to that project and leave the other project's commands running. A cancelled worker must release its execution slot. Manually returning active work to Ready must retire the previous worker before dispatching a replacement. Disabling Project Autopilot pauses automatic initiative work even when general Ready pickup remains enabled.

### Startup and session discovery

Startup must install the worker executor and tool callbacks before recovering the queue. A paused review released after startup must run with the selected executor. Repeating the cold-start test exposed the initial executor overwriting the selected one.

On Windows, skipping an attachment directory could also skip later sessions on the same day. Create three sibling sessions with their own assets and a file named `session.jsonl` inside each attachment directory. The store must find all three real journals, exclude the attachments and preserve children of long chats during retention.

## Reproducing the checks

Use a disposable checkout. The HTTP check starts a local test Core and a deterministic loopback model, launches two real commands, kills only the test Core while the second plan is pending, then restarts it. Each worker reads randomly generated input through the file tool and exports one row. The test compares the files with the original input independently of the model's reports. It also checks the worker IDs, the final citation, one launch per command, the original process IDs, exit code 7 and independent cancellation of the second command. On Linux and macOS it enables Code Mode for the disposable Core and checks captured output before and after the crash. It needs no model credentials. Linux CI runs both crash cases against the release build.

The `--interrupt-worker` variant crashes Core after the worker saves a result and before the worker confirms its finish. One command exits while Core is down. Its supervisor must record the exit before Core starts again. The test checks that recovery blocks the goal, links the exact task, and waits for manual confirmation. The report must count one human status change in this case and zero during the planning crash.

To compare two binaries, build the target branch in a second checkout and set `BASELINE` to the absolute path of its `sloppy` executable. Keep each executable beside its own SwiftPM resources. The comparison starts that binary first. It creates a control ticket with pickup enabled and waits for the terminal worker event to be recorded. It queues three tickets with pickup paused, then resumes pickup. It observes pickup for up to ten seconds and allows the workers already admitted up to forty seconds from resumption to finish. Both times are printed separately. It cancels outstanding Ready tickets after observation so they cannot leak into the candidate run. It upgrades the same disposable workspace and repeats the workload. It checks every exported file and verifies that the two equal windows in the report match the observed completions.

The short check measures prompt dispatch. It cancels unclaimed tasks before the default maintenance sweep can run. For an end-to-end comparison, repeat with `--pickup-window 90` so both versions get a chance to pick up work during a sweep. Compare the time from resuming pickup to the last assignment and the last verified file, even when both versions finish every task. The option takes a positive number of seconds and applies equally to both versions. Workers have a further 30 seconds beyond the pickup window to finish.

```sh
python3 -B scripts/check-autonomy.py "$(swift build --show-bin-path)/sloppy" --compare-with "$BASELINE"
python3 -B scripts/check-autonomy.py "$(swift build --show-bin-path)/sloppy" --compare-with "$BASELINE" --pickup-window 90
```

Run the crash and regression checks independently.

```sh
swift test --no-parallel --filter 'Autonomy|ProjectDispatchTests|InitiativeGoalLoopTests|GoalContinuationRecoveryTests|ProcessRecoveryTests|projectAutopilotCarriesAnInitiative'
swift build --product sloppy
python3 -B scripts/check-autonomy.py "$(swift build --show-bin-path)/sloppy"
python3 -B scripts/check-autonomy.py "$(swift build --show-bin-path)/sloppy" --interrupt-worker
python3 -B scripts/test-measure-autonomy.py
(cd Dashboard && npm run typecheck && npm run build && node tests/projectAutonomy.browser.mjs)
```

For the baseline, copy only `Tests/sloppyTests/AutonomyBaselineTests.swift` and `Tests/sloppyTests/AutonomyWakeTests.swift` into a clean checkout of `e7195f4c`. Run the following in both checkouts. The original implementation fails the five new tests. The `--process-only` option on the HTTP check also works against the original binary to reproduce the missing process handle.

```sh
SLOPPY_AUTONOMY_BENCHMARK=1 swift test --no-parallel --filter 'AutonomyBaselineTests|AutonomyWakeTests'
```

## Measurement on a real project

### Measuring all Ready work

With four Ready tickets, one successful worker and three unclaimed tickets, a worker-only report can show 100% success. The queue completion rate must report one of four (25%) for that window. It must include unclaimed work, require a recorded start and final completion, and exclude completions that required a user status change after Ready. If no ticket has enough follow-up time, report `null`.

### Comparing a project before and after rollout

Use the read-only report on a project in the Sloppy workspace. Compare similar task mixes, model versions, agent permissions and review policies, over equal periods. Use UTC timestamps or include a time zone offset. The report reads the local `.meta` JSON histories and emits aggregate counts. No task text or identifiers are emitted. Set `ROLLOUT` to the actual time the new dispatcher was enabled for this project. By default the comparison uses equal windows on each side of the rollout, ending now. Supply `--until` for a reproducible snapshot.

```sh
python3 -B scripts/measure_autonomy.py "$WORKSPACE/projects/$PROJECT" --rollout "$ROLLOUT"
python3 -B scripts/measure_autonomy.py "$WORKSPACE/projects/$PROJECT" --rollout "$ROLLOUT" --until "$END"
```

Completion measures use the window in which the first recorded worker started. Outcomes after the cutoff are treated as pending. The `change` section shows the difference between the later and earlier period. Rates use percentage points (`_pp`), times use seconds, and a missing sample gives `null`.

- `first_worker_within_5s_of_ready_percent` uses the first Ready transition, including tickets that never got a worker. It excludes tickets with a prior worker and those without five full seconds of observation before cutoff. A worker start is the recorded reservation. Project pauses, occupied slots and policy holds can reduce this rate.
- `ready_to_done_without_user_status_change_percent` uses that same Ready group as its denominator. It counts tasks that have reached Done by the cutoff with a recorded worker start, a completed last worker and no user status change after the initial Ready transition. A late start can still count as a completion. Long-running, cancelled and unclaimed tasks reduce this rate. Allow enough time for tasks to finish before comparing windows.
- `done_without_user_status_change_percent` counts tasks in Done with a completed final worker and no recorded user status change after starting, among tasks with a recorded start status. The single-worker version excludes handoffs and retries. Comments and help in other channels can go unobserved.
- Compare multiple workers, restarts after failure or reclaim, and tasks reopened after Done. A re-opened task can reflect recovery of an uncertain result or a defect. Inspect the reason before counting it as a quality problem.
- Ready-to-worker latency uses adjacent Ready and In Progress transitions with second precision. Time to Done starts at the first worker and includes retries. The sample counts, blocked tasks and open attempts help interpret incomplete histories.

Judge a pilot by completed work with fewer interventions and shorter waits. Check the underlying acceptance tests, failed attempts, unresolved work and model cost per accepted task alongside the completion rate. A faster scheduler alone cannot establish higher-quality model output or savings.
