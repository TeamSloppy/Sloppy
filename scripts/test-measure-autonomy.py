#!/usr/bin/env python3
"""Offline regression checks for the project autonomy report."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from measure_autonomy import compare, measure, timestamp


def at(second):
    return f"2026-04-15T08:30:{second:02d}Z"


def run(worker, outcome="completed", start=4, end=8):
    return {"workerId": worker, "outcome": outcome, "startedAt": at(start), "endedAt": at(end)}


def status(value, second, actor="system"):
    return {"field": "status", "createdAt": at(second), "newValue": value, "actorId": actor}


class PickupWindowTests(unittest.TestCase):
    def test_invalid_window_is_rejected_before_starting_core(self):
        script = Path(__file__).with_name("check-autonomy.py")
        for options, message in [
            (["--pickup-window", "90"], "requires --compare-with"),
            (["--compare-with", "baseline", "--pickup-window", "0"], "must be positive"),
            (["--compare-with", "baseline", "--pickup-window", "-1"], "must be positive"),
        ]:
            with self.subTest(options=options):
                result = subprocess.run([sys.executable, "-B", str(script), "candidate", *options],
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 2)
                self.assertIn(message, result.stderr)


class ReportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.project = Path(directory.name)
        self.meta = self.project / ".meta"
        self.meta.mkdir()

    def task(self, key, runs, statuses):
        for prefix, rows in [("runs", runs), ("activities", statuses)]:
            (self.meta / f"task-{prefix}-{key}.json").write_text(json.dumps(rows), encoding="utf-8")

    def test_denominators_retries_handoffs_and_privacy(self):
        started = [status("ready", 1, "user"), status("in_progress", 4)]
        self.task("secret-title", [run("private-worker")], started + [status("done", 8, "agent:a")])
        self.task("retried", [run("b", "failed"), run("c", start=10, end=15)], started + [status("done", 15)])
        self.task("manual", [run("d")], started + [status("done", 8, "user")])
        self.task("review", [run("e"), run("e", "needs_review")], started + [status("needs_review", 8)])
        self.task("unmeasured", [run("f", "reclaimed")], [])
        self.task("waiting", [], [status("ready", 3)])
        self.task("synthetic", [run(None)], [status("done", 8, "user")])
        result = measure(self.project)
        self.assertEqual(result["tasks_with_worker"], 5)
        self.assertEqual(result["distinct_worker_attempts"], 6)
        self.assertEqual(result["tasks_with_recorded_start_status"], 4)
        self.assertEqual(result["single_worker_done_percent"], 25)
        self.assertEqual(result["done_without_user_status_change_percent"], 50)
        self.assertEqual(result["user_status_change_percent"], 25)
        self.assertEqual(result["first_worker_to_done_samples"], 3)
        self.assertEqual(result["tasks_with_user_status_change_after_start"], 1)
        self.assertEqual(result["tasks_with_multiple_workers"], 1)
        self.assertEqual(result["restarts_after_failure_or_reclaim"], 1)
        self.assertEqual(result["reclaimed_attempts"], 1)
        self.assertEqual(result["last_status_ready_without_worker"], 1)
        self.assertEqual(result["median_ready_to_first_worker_seconds"], 3)
        self.assertNotIn("secret-title", json.dumps(result))
        self.assertNotIn("private-worker", json.dumps(result))

    def test_cutoff_cannot_use_future_outcomes_or_double_count_a_task(self):
        self.task("a", [run("a")], [status("ready", 4), status("in_progress", 4), status("done", 8)])
        early = measure(self.project, until=timestamp(at(8)))
        self.assertEqual(early["single_worker_done_percent"], 0)
        self.assertEqual(early["open_attempts_at_cutoff"], 1)
        self.assertEqual(early["median_ready_to_first_worker_seconds"], 0)
        late = measure(self.project, since=timestamp(at(8)))
        self.assertEqual(late["tasks_with_worker"], 0)
        self.assertIsNone(late["single_worker_done_percent"])
        self.assertIsNone(late["median_ready_to_first_worker_seconds"])

    def test_comparison_splits_at_rollout_and_measures_reopening(self):
        self.task("old", [run("x")], [status("ready", 1), status("in_progress", 4),
                                      status("done", 8, "user"), status("blocked", 9)])
        self.task("new", [run("y", start=10, end=12)], [status("ready", 9), status("in_progress", 10),
                                                       status("done", 12)])
        result = compare(self.project, timestamp(at(10)), until=timestamp(at(20)))
        self.assertEqual(timestamp(result["since"]), timestamp(at(0)))
        self.assertEqual(result["before"]["tasks_reopened_after_done"], 1)
        self.assertEqual(result["after"]["tasks_reopened_after_done"], 0)
        self.assertEqual(result["change"]["done_without_user_status_change_pp"], 100)
        self.assertEqual(result["change"]["user_status_change_pp"], -100)
        self.assertEqual(result["change"]["median_ready_to_first_worker_seconds"], -2)
        self.assertIsNone(result["change"]["median_first_worker_to_done_seconds"])
        self.assertEqual(result["after"]["median_first_worker_to_done_seconds"], 2)

    def test_empty_groups_do_not_claim_improvements(self):
        result = compare(self.project, timestamp(at(10)), until=timestamp(at(20)))
        self.assertTrue(all(delta is None for delta in result["change"].values()))
        with self.assertRaises(ValueError):
            compare(self.project, timestamp(at(10)), until=timestamp(at(9)))

    def test_ready_cohort_includes_unclaimed_tasks_and_excludes_partial_windows(self):
        self.task("unclaimed", [], [status("ready", 1)])
        self.task("late", [run("x", start=7)], [status("ready", 1), status("in_progress", 7)])
        self.task("crossing", [run("y", start=11, end=12)], [status("ready", 8), status("in_progress", 11)])
        self.task("on-time", [run("z", start=15, end=16)], [status("ready", 10), status("in_progress", 15)])
        self.task("recent", [run("w", start=18, end=19)], [status("ready", 17), status("in_progress", 18)])
        result = compare(self.project, timestamp(at(10)), until=timestamp(at(20)))
        self.assertEqual(result["before"]["first_ready_with_5s_followup"], 2)
        self.assertEqual(result["before"]["first_worker_within_5s_of_ready"], 0)
        self.assertEqual(result["after"]["first_ready_with_5s_followup"], 1)
        self.assertEqual(result["after"]["first_worker_within_5s_of_ready"], 1)
        self.assertEqual(result["change"]["first_worker_within_5s_of_ready_pp"], 100)

    def test_queue_completion_includes_unclaimed_tasks_even_if_every_worker_finished(self):
        for label, offset, count in [("before", 0, 1), ("after", 15, 4)]:
            for index in range(4):
                task = f"{label}-{index}"
                statuses = [status("ready", offset + 1, "user")]
                runs = []
                if index < count:
                    statuses += [status("in_progress", offset + 3), status("done", offset + 8)]
                    runs.append(run(task, start=offset + 3, end=offset + 8))
                self.task(task, runs, statuses)
        report = compare(self.project, timestamp(at(15)), until=timestamp(at(30)))
        self.assertEqual(report["before"]["done_without_user_status_change_percent"], 100)
        self.assertEqual(report["after"]["done_without_user_status_change_percent"], 100)
        key = "ready_to_done_without_user_status_change"
        self.assertEqual(report["before"][key], 1)
        self.assertEqual(report["before"][key + "_percent"], 25)
        self.assertEqual(report["after"][key + "_percent"], 100)
        self.assertEqual(report["change"][key + "_pp"], 75)

    def test_queue_completion_requires_evidence_and_no_manual_requeue_before_cutoff(self):
        ready = [status("ready", 1, "user")]
        done = [status("in_progress", 4), status("done", 8)]
        self.task("manual", [run("a")], ready + [status("blocked", 2), status("ready", 3, "user")] + done)
        self.task("incomplete", [run("b", end=10)], ready + done)
        self.task("missing-start", [run("c")], ready + [status("done", 8)])
        self.task("help", [run("d")], ready + [status("in_progress", 4), status("done", 8, "user")])
        self.task("late", [run("e", start=7)], ready + [status("in_progress", 7), status("done", 8)])
        key = "ready_to_done_without_user_status_change_percent"
        self.assertIsNone(measure(self.project, until=timestamp(at(5)))[key])
        report = measure(self.project, until=timestamp(at(10)))
        self.assertEqual(report["first_ready_with_5s_followup"], 5)
        self.assertEqual(report[key], 20)
        self.assertIsNone(measure(self.project, since=timestamp(at(3)))[key])

    def test_corrupt_history_is_not_counted_as_no_activity(self):
        (self.meta / "task-runs-invalid.json").write_text("truncated", encoding="utf-8")
        with self.assertRaises(ValueError):
            measure(self.project)


if __name__ == "__main__":
    unittest.main()
