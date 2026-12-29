#!/usr/bin/env python3
"""Compare project task histories locally. Reads only structured run and status records."""

import argparse
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
from statistics import median


def timestamp(value):
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("Include Z or a UTC offset in each timestamp")
    return parsed


def records(path):
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, list) or not all(isinstance(item, dict) for item in data):
        raise ValueError("Expected a JSON array of records")
    return data


def percent(count, sample):
    return round(100 * count / sample, 1) if sample else None


def measure(project, since=None, until=None):
    """Group tasks by first worker reservation. Use only outcomes recorded before the cutoff."""
    folder = project / ".meta"
    if not folder.is_dir():
        raise ValueError("Expected a Sloppy project directory containing .meta")
    if since and until and since >= until:
        raise ValueError("The start of the window must precede the end")

    def included(at):
        return (since is None or since <= at) and (until is None or at < until)

    tasks = workers = single = repeats = after_failure = reclaimed = blocked = open_attempts = 0
    ready_without_worker = user_changes = known_starts = ready_done = 0
    ready_observed = picked_up = 0
    observed_until = until or datetime.now(timezone.utc)
    done_without_changes = reopened = 0
    lags, durations = [], []
    ids = {file.stem[len(prefix):] for prefix in ("task-runs-", "task-activities-")
           for file in folder.glob(prefix + "*.json")}
    for key in ids:
        history = folder / f"task-activities-{key}.json"
        attempts = folder / f"task-runs-{key}.json"
        statuses = []
        for entry in records(history) if history.exists() else []:
            if entry["field"] == "status":
                at = timestamp(entry["createdAt"])
                if until is None or at < until:
                    statuses.append((at, entry.get("newValue"), entry.get("actorId")))
        statuses.sort(key=lambda item: item[0])

        runs = {}
        for run in records(attempts) if attempts.exists() else []:
            worker = run.get("workerId")
            if not worker:
                continue  # Manual status changes can create synthetic runs.
            start = timestamp(run["startedAt"])
            if until and start >= until:
                continue
            end = timestamp(run["endedAt"]) if run.get("endedAt") else None
            outcome = run["outcome"] if end and (not until or end < until) else "running"
            # Several records can refer to a single worker, e.g. a review handoff.
            runs[worker] = (runs.get(worker, (start,))[0], outcome)

        ordered = sorted(runs.values(), key=lambda item: item[0])
        # Also count work that never got a worker. Give both windows the same
        # follow-up time, even when a worker started immediately before cutoff.
        ready_index = next((i for i, (_, status, _) in enumerate(statuses) if status == "ready"), None)
        ready = statuses[ready_index][0] if ready_index is not None else None
        in_ready_cohort = (ready is not None and included(ready)
                           and (not ordered or ready <= ordered[0][0])
                           and ready + timedelta(seconds=5) < observed_until)
        if in_ready_cohort:
            ready_observed += 1
            picked_up += bool(ordered) and ordered[0][0] <= ready + timedelta(seconds=5)
        if not ordered:
            if statuses and statuses[-1][1] == "ready" and included(statuses[-1][0]):
                ready_without_worker += 1
            continue
        first = ordered[0][0]
        if not included(first):
            continue
        tasks += 1
        workers += len(ordered)
        repeats += len(ordered) > 1
        after_failure += sum(outcome in ("failed", "reclaimed") for _, outcome in ordered[:-1])
        reclaimed += sum(outcome == "reclaimed" for _, outcome in ordered)
        last_status = statuses[-1][1] if statuses else None
        blocked += last_status in ("blocked", "waiting_input")
        open_attempts += sum(outcome == "running" for _, outcome in ordered)
        # Files have one-second precision. Preserve insertion order on ties.
        start_index = max((i for i, (at, status, _) in enumerate(statuses)
                           if status == "in_progress" and at <= first),
                          key=lambda i: statuses[i][0], default=None)
        if start_index is not None:
            known_starts += 1
            if start_index > 0 and statuses[start_index - 1][1] == "ready":
                lags.append((first - statuses[start_index - 1][0]).total_seconds())
            following = statuses[start_index + 1:]
            changed = any(actor == "user" for _, _, actor in following)
            user_changes += changed
            reopened += any(prev[1] == "done" and curr[1] != "done" for prev, curr in zip(following, following[1:]))
            if ordered[-1][1] == "completed" and last_status == "done":
                done_without_changes += not changed
                single += len(ordered) == 1 and not changed
                # Count from Ready, including any manual intervention before the
                # first worker. Unclaimed tickets stay in the denominator.
                if in_ready_cohort and ready_index < start_index:
                    ready_done += not any(actor == "user" for _, _, actor in statuses[ready_index + 1:])
                if statuses[-1][0] >= first:
                    durations.append((statuses[-1][0] - first).total_seconds())

    return {
        "tasks_with_worker": tasks,
        "tasks_with_recorded_start_status": known_starts,
        "distinct_worker_attempts": workers,
        "single_worker_done_without_user_status_change": single,
        "single_worker_done_percent": percent(single, known_starts),
        "done_without_user_status_change": done_without_changes,
        "done_without_user_status_change_percent": percent(done_without_changes, known_starts),
        "tasks_with_user_status_change_after_start": user_changes,
        "user_status_change_percent": percent(user_changes, known_starts),
        "tasks_reopened_after_done": reopened,
        "tasks_with_multiple_workers": repeats,
        "restarts_after_failure_or_reclaim": after_failure,
        "reclaimed_attempts": reclaimed,
        "last_status_blocked_or_waiting_input": blocked,
        "open_attempts_at_cutoff": open_attempts,
        "last_status_ready_without_worker": ready_without_worker,
        "first_ready_with_5s_followup": ready_observed,
        "ready_to_done_without_user_status_change": ready_done,
        "ready_to_done_without_user_status_change_percent": percent(ready_done, ready_observed),
        "first_worker_within_5s_of_ready": picked_up,
        "first_worker_within_5s_of_ready_percent": percent(picked_up, ready_observed),
        "ready_to_first_worker_samples": len(lags),
        "median_ready_to_first_worker_seconds": median(lags) if lags else None,
        "first_worker_to_done_samples": len(durations),
        "median_first_worker_to_done_seconds": median(durations) if durations else None,
    }


def compare(project, rollout, since=None, until=None):
    """Split by first worker start. By default give each group an equal observation window."""
    until = until or datetime.now(timezone.utc)
    since = since or rollout - (until - rollout)
    if not since < rollout < until:
        raise ValueError("The rollout must be between the start and end dates")
    before = measure(project, since, rollout)
    after = measure(project, rollout, until)

    def delta(key):
        if before[key] is None or after[key] is None:
            return None
        return round(after[key] - before[key], 2)

    return {
        "since": since.isoformat(), "rollout": rollout.isoformat(), "until": until.isoformat(),
        "before": before, "after": after,
        "change": {
            "done_without_user_status_change_pp": delta("done_without_user_status_change_percent"),
            "single_worker_done_pp": delta("single_worker_done_percent"),
            "user_status_change_pp": delta("user_status_change_percent"),
            "first_worker_within_5s_of_ready_pp": delta("first_worker_within_5s_of_ready_percent"),
            "ready_to_done_without_user_status_change_pp": delta("ready_to_done_without_user_status_change_percent"),
            "median_ready_to_first_worker_seconds": delta("median_ready_to_first_worker_seconds"),
            "median_first_worker_to_done_seconds": delta("median_first_worker_to_done_seconds"),
        },
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path, help="Workspace projects/<project-id> directory")
    parser.add_argument("--since", type=timestamp, help="First worker at or after this ISO 8601 timestamp")
    parser.add_argument("--until", type=timestamp, help="Exclude events from this ISO 8601 timestamp onward")
    parser.add_argument("--rollout", type=timestamp,
                        help="Compare windows around this ISO 8601 timestamp. Defaults to equal windows ending now.")
    args = parser.parse_args()
    try:
        if args.rollout:
            report = compare(args.project, args.rollout, args.since, args.until)
        else:
            report = measure(args.project, args.since, args.until)
        print(json.dumps(report, indent=2))
    except (OSError, ValueError, TypeError, KeyError) as error:
        parser.error(f"Cannot measure project history ({type(error).__name__}). Check the path, dates and JSON records.")
