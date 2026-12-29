#!/usr/bin/env python3
"""Exercise crash recovery or compare two Core versions in a disposable workspace."""

import argparse
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

from measure_autonomy import compare, measure, records, timestamp


class GoalFixture(ThreadingHTTPServer):
    """Loopback-only Chat Completions peer with two predefined decisions, no real model."""

    def __init__(self, interrupt_worker, directory, row_count=2):
        super().__init__(("127.0.0.1", 0), FixtureHandler)
        self.directory = directory
        self.directory.mkdir()
        self.rows = [{"id": i + 1, "value": secrets.token_hex(8)} for i in range(row_count)]
        (self.directory / "rows.json").write_text(json.dumps(self.rows), encoding="utf-8")
        self.writes = []
        self.worker_request = None
        self.worker_command = None
        self.interrupt_worker = interrupt_worker
        self.interrupt_here = threading.Event()
        self.crashed = threading.Event()
        self.plans = 0
        self.assessments = 0
        self.calls = 0
        self.error = None
        self.citation = None

    def verify_files(self, count):
        # Check the on-disk export independently of the model's completion notes.
        assert self.writes == list(range(1, count + 1)), self.writes
        exports = sorted(self.directory.glob("row-*.json"))
        assert [json.loads(path.read_text(encoding="utf-8")) for path in exports] == self.rows[:count]

    def hold_for_crash(self):
        self.interrupt_here.set()
        if not self.crashed.wait(60):
            raise RuntimeError("The test did not interrupt Core")
        return None, None

    def worker_target(self, body):
        return self.plans, f"PROBE-{self.plans * 2}"

    def turn(self, body):
        tools = {item["function"]["name"] for item in body.get("tools", [])}
        self.calls += 1
        if not tools:
            if self.plans == self.assessments:
                # The second step and its budget are in SQLite, but the planner has not replied.
                if self.plans == 1 and not self.interrupt_worker and not self.crashed.is_set():
                    return self.hold_for_crash()
                self.plans += 1
                assert self.plans <= 2, "Duplicate plan"
                return json.dumps({"subtasks": [{"id": "export", "title": f"Check row {self.plans}",
                                                 "description": "Verify the fixture", "dependsOn": []}]}), None

            self.assessments += 1
            content = body["messages"][-1]["content"]
            prompt = content if isinstance(content, str) else content[0]["text"]
            reports = json.loads(prompt.splitlines()[-1])["results"]
            task_id = f"PROBE-{self.assessments * 2}"
            report = next(item for item in reports if item["taskID"] == task_id)
            if self.assessments == 1:
                return json.dumps({"verdict": "next", "title": "Complete export",
                                   "reason": "Second row missing", "objective": "Verify row two"}), None
            self.citation = {"metric": 0, "resultID": report["resultID"]}
            return json.dumps({"verdict": "achieved", "reason": "Both rows checked",
                               "citations": [self.citation]}), None

        # The worker can use the streamed or non-streamed provider path. Advance only
        # on actual tool receipts. Memory checkpoints have a separate set of tools.
        if "project_task_update" in tools:
            if self.interrupt_worker and self.crashed.is_set():
                raise AssertionError("Replayed an interrupted tool after restart")
            row, task_id = self.worker_target(body)
            receipts = [item for item in body["messages"] if item["role"] == "tool"]
            for receipt in receipts:
                assert json.loads(receipt["content"])["ok"], receipt
            start_command = self.interrupt_worker and self.plans == 2
            if len(receipts) == 0:
                name = "files_read"
                args = {"path": str(self.directory / "rows.json")}
            elif len(receipts) == 1:
                name = "files_write"
                rows = json.loads(json.loads(receipts[0]["content"])["data"]["content"])
                args = {"path": str(self.directory / f"row-{row}.json"), "content": json.dumps(rows[row - 1])}
                self.writes.append(row)
            elif start_command and len(receipts) == 2:
                name = "runtime_process"
                args = self.worker_request
            elif len(receipts) == 2 + int(start_command):
                if start_command:
                    self.worker_command = json.loads(receipts[-1]["content"])["data"]
                name = "project_task_update"
                args = {"projectId": "probe", "taskId": task_id, "status": "done",
                        "completionConfidence": "done", "completionNote": f"Verified row {row}."}
            elif len(receipts) == 3 + int(start_command):
                # The tool wrote the result, but there is no terminal worker event yet.
                if start_command:
                    return self.hold_for_crash()
                name = "agent_delegate_finish"
                args = {"status": "completed", "summary": f"Verified row {row}."}
            else:
                return "Checked.", None
            assert name in tools, (name, tools)
            return None, {"id": f"test-{self.calls}", "type": "function",
                          "function": {"name": name, "arguments": json.dumps(args)}}
        return "No changes.", None


class FixtureHandler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        try:
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            content, call = self.server.turn(body)
            if content is None and call is None:
                return
        except Exception as exc:
            self.server.error = exc
            self.send_error(500)
            return
        reason = "tool_calls" if call else "stop"
        meta = {"id": f"chatcmpl-{self.server.calls}", "created": int(time.time()), "model": "local-check"}
        self.send_response(200)
        if body.get("stream"):
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            part = {"tool_calls": [dict(index=0, **call)]} if call else {"content": content}
            for delta, finish in [({"role": "assistant"}, None), (part, None), ({}, reason)]:
                choice = {"index": 0, "delta": delta, "finish_reason": finish}
                chunk = dict(meta, object="chat.completion.chunk", choices=[choice])
                self.wfile.write(("data: " + json.dumps(chunk) + "\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n")
        else:
            message = {"role": "assistant", "content": content}
            if call:
                message["tool_calls"] = [call]
            choice = {"index": 0, "message": message, "finish_reason": reason}
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(dict(meta, object="chat.completion", choices=[choice])).encode())


def create_project(api, fixture):
    api("agents", {"id": "builder", "displayName": "Builder", "role": "Test", "isSystem": False})
    api("agents/builder/tools", {"version": 1, "defaultPolicy": "deny",
                                "guardrails": {"allowedWriteRoots": [str(fixture.directory)]},
                                "tools": {"project.task_update": True, "agent_delegate.finish": True,
                                          "files.read": True, "files.write": True,
                                          "runtime.process": fixture.interrupt_worker}}, "PUT")
    api("projects", {"id": "probe", "name": "Probe", "channels": [{"title": "Test", "channelId": "loop"}]})


def begin_goal(api, fixture, process):
    create_project(api, fixture)
    api("projects/probe", {"automaticTaskPickupEnabled": True, "autopilotSettings": {
        "enabled": True, "mode": "sequential", "defaultAgentId": "builder", "agentTaskLimits": {"builder": 1},
        "canEditFiles": True, "canRunCommands": fixture.interrupt_worker
    }}, "PATCH")
    api("projects/probe/initiatives", {
        "title": "Validate export", "goal": "Export each row of rows.json to its own file",
        "successMetrics": ["Two matching row files."],
        "constraints": ["Use only the fixture."],
        "metadata": {"sloppy.goalMode": "enabled", "sloppy.goalStepLimit": "2"}
    })
    deadline = time.monotonic() + 40
    while not fixture.interrupt_here.wait(0.1):
        if fixture.error:
            raise fixture.error
        if process.poll() is not None:
            raise RuntimeError(f"Core exited before the planned interruption (exit {process.returncode})")
        if time.monotonic() >= deadline:
            raise RuntimeError(f"No second step: {api('projects/probe/initiatives')}")
    tasks = {item["id"]: item for item in api("projects/probe")["tasks"]}
    if fixture.interrupt_worker:
        assert len(tasks) == 4 and tasks["PROBE-4"]["status"] == "done", tasks
        assert tasks["PROBE-4"]["dispatch"]["phase"] == "executing"
    else:
        assert len(tasks) == 3 and tasks["PROBE-3"]["status"] == "backlog", tasks
    assert tasks["PROBE-2"]["dispatch"]["phase"] == "settled"
    fixture.verify_files(2 if fixture.interrupt_worker else 1)
    return tasks["PROBE-2"]["dispatch"]["workerID"]


def await_phase(api, fixture, phase):
    deadline = time.monotonic() + 40
    while time.monotonic() < deadline:
        if fixture.error:
            raise fixture.error
        goal = api("projects/probe/initiatives")["initiatives"][0]
        if goal["phase"] == phase:
            return goal
        time.sleep(0.15)
    raise AssertionError(f"Expected {phase}, got {goal}")


def verify_goal(api, fixture, original_worker):
    if fixture.interrupt_worker:
        goal = await_phase(api, fixture, "blocked")
        assert goal["metadata"]["sloppy.goalBlockedTaskID"] == "PROBE-4"
        assert fixture.assessments == 1
        tasks = {item["id"]: item for item in api("projects/probe")["tasks"]}
        assert tasks["PROBE-4"]["status"] == "blocked" and tasks["PROBE-4"]["dispatch"]["phase"] == "settled"
        # Simulate the user verifying the saved result, without running the tool again.
        fixture.verify_files(2)
        api("projects/probe/tasks/PROBE-4", {"status": "done", "completionConfidence": "done",
            "completionNote": "Both fixture rows inspected and confirmed."}, "PATCH")
        print("PASS ambiguous result blocked until manual confirmation, no replay")
    goal = await_phase(api, fixture, "done")
    assert goal["metadata"]["sloppy.goalStepsUsed"] == "2"
    assert fixture.plans == fixture.assessments == 2
    citations = json.loads(goal["metadata"]["sloppy.goalCitations"])
    assert citations == [dict(fixture.citation, taskID="PROBE-4")], citations
    tasks = {item["id"]: item for item in api("projects/probe")["tasks"]}
    assert len(tasks) == 4 and all(t["status"] == "done" for t in tasks.values())
    assert tasks["PROBE-2"]["dispatch"]["workerID"] == original_worker, "First task was replayed"
    assert tasks["PROBE-4"]["dispatch"]["phase"] == "settled"
    fixture.verify_files(2)
    print("PASS two steps across crash, both exported files match input, first worker unchanged, final citation verified")


@contextmanager
def running_core(executable, root, fixture):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    token = secrets.token_hex(24)
    config = root / "sloppy.json"
    model = {"title": "local-check", "apiKey": "test", "apiUrl": f"http://127.0.0.1:{fixture.server_port}/v1",
             "model": "openai-api:local-check"} if fixture else {
        "title": "local-test", "apiKey": "", "apiUrl": "http://127.0.0.1:1", "model": "demo", "disabled": True
    }
    config.write_text(json.dumps({
        "listen": {"host": "127.0.0.1", "port": port},
        "workspace": {"name": "crash-test", "basePath": str(root)},
        "auth": {"token": token},
        "sqlitePath": str(root / "test.sqlite"),
        "memory": {"backend": "sqlite-local-vectors"},
        "gateways": [],
        "models": [model],
    }), encoding="utf-8")
    env = {key: value for key, value in os.environ.items()
           if key.upper() in {"PATH", "PATHEXT", "SYSTEMROOT", "WINDIR", "COMSPEC", "TEMP", "TMP", "LANG",
                              "PROGRAMFILES", "PROGRAMFILES(X86)", "PROGRAMDATA", "PROGRAMW6432",
                              "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE", "SYSTEMDRIVE", "OS", "COMPUTERNAME"}}
    local = root / "AppData" / "Local"
    roaming = root / "AppData" / "Roaming"
    for folder in (local, roaming, root / ".local/share", root / ".cache"):
        folder.mkdir(parents=True, exist_ok=True)
    env.update(HOME=str(root), USERPROFILE=str(root), APPDATA=str(roaming), LOCALAPPDATA=str(local),
               USERNAME="sloppy-test")
    # The HTTP tool exposes captureOutput and wait on the QuickJS platforms.
    capture = sys.platform in {"linux", "darwin"}
    if capture:
        env["SLOPPY_CODEMODE_ENABLED"] = "1"
    if os.name == "nt":
        # A development binary must find the matching Swift runtime ahead of DLLs from other apps.
        info = json.loads(subprocess.check_output(["swift", "-print-target-info"]))
        env["PATH"] = os.pathsep.join([*info["paths"]["runtimeLibraryPaths"], env["PATH"]])
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def api(path, body=None, method=None):
        data = json.dumps(body).encode() if body is not None else None
        request = urllib.request.Request(f"http://127.0.0.1:{port}/v1/{path}", data=data, method=method,
                                         headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
        try:
            with opener.open(request, timeout=15) as result:
                return json.load(result)
        except TimeoutError as error:
            raise RuntimeError(f"Timeout waiting for {path}") from error
        except urllib.error.HTTPError as error:
            raise RuntimeError(f"{path} returned {error.code} {error.read().decode()[:500]}") from error

    def start(log):
        process = subprocess.Popen([str(executable), "run", "--no-gui", "--no-bootstrap-bulletin",
                                    "--config-path", str(config)], cwd=root, env=env, stdout=log,
                                   stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        try:
            deadline = time.monotonic() + 40
            while process.poll() is None and time.monotonic() < deadline:
                try:
                    api("agents")
                    return process
                except (urllib.error.URLError, ConnectionError):
                    time.sleep(0.1)
            raise RuntimeError(f"Core did not become ready (exit {process.poll()})")
        except BaseException:
            process.kill()
            process.wait()
            raise

    with (root / "core.log").open("ab") as log:
        process = start(log)

        def restart():
            nonlocal process
            assert process.poll() is not None
            process = start(log)

        try:
            yield api, process, capture, restart
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=15)
            time.sleep(0.5)


def check(executable, root, fixture):
    with running_core(executable, root, fixture) as (api, process, capture, restart):
        try:
            agent = "agents/crash-test"
            api("agents", {"id": "crash-test", "displayName": "Recovery test", "role": "Test", "isSystem": False})
            api(f"{agent}/tools", {"version": 1, "defaultPolicy": "deny", "tools": {"runtime.process": True},
                                  "guardrails": {}}, "PUT")
            session = api(f"{agent}/sessions", {"title": "Recovery", "kind": "chat"})["id"]

            def tool(action, **arguments):
                result = api(f"{agent}/sessions/{session}/tools/invoke",
                             {"tool": "runtime.process", "arguments": dict(action=action, **arguments)})
                if not result["ok"]:
                    raise RuntimeError(f"{action} failed {result.get('error')}")
                return result["data"]

            marker = root / "starts"
            finish = root / "release"
            second = root / "second"
            exit_while_down = fixture and fixture.interrupt_worker
            second_finish = root / "offline-release" if exit_while_down else finish
            # The child has a hard deadline even if this test is interrupted.
            child = (
                "import os,sys,time,pathlib\n"
                "with open(sys.argv[1], 'a') as f: f.write(str(os.getpid()) + '\\n')\n"
                "print('before-crash', flush=True)\n"
                "for _ in range(900):\n"
                "    if pathlib.Path(sys.argv[2]).exists(): break\n"
                "    time.sleep(.1)\n"
                "print('after-crash', flush=True)\n"
                "sys.exit(7)\n"
            )
            created = tool("start", command=sys.executable, arguments=["-c", child, str(marker), str(finish)],
                           captureOutput=capture)
            sibling = tool("start", command=sys.executable, arguments=["-c", child, str(second), str(second_finish)])
            deadline = time.monotonic() + 10
            while not (marker.exists() and second.exists()) and time.monotonic() < deadline:
                time.sleep(0.05)
            assert marker.exists() and second.exists(), "Children did not start"
            if fixture:
                fixture.worker_request = {
                    "action": "start", "command": sys.executable,
                    "arguments": ["-c", child, str(root / "worker-starts"), str(root / "worker-release")]
                }
                worker_id = begin_goal(api, fixture, process)
            print(f"Stopping test Core with live child {created['pid']}", flush=True)
            crashed_at = time.monotonic()
            process.kill()
            process.wait(timeout=10)
            if fixture:
                fixture.crashed.set()
            if exit_while_down:
                # Require the supervisor to save the terminal record without Core's help.
                second_finish.touch()
                receipt = root / "crash-test/runtime/processes" / (sibling["processId"] + ".json")
                deadline = time.monotonic() + 10
                while json.loads(receipt.read_text(encoding="utf-8")).get("exitCode") != 7:
                    if time.monotonic() >= deadline:
                        raise RuntimeError("The supervisor did not record the offline exit")
                    time.sleep(0.05)
            restart()
            resumed = tool("status", processId=created["processId"])
            for key in ["processId", "pid", "startedAt"]:
                assert resumed[key] == created[key], resumed
            assert resumed["running"], resumed
            elapsed = time.monotonic() - crashed_at
            stopped = tool("status" if exit_while_down else "stop", processId=sibling["processId"])
            assert not stopped["running"] and stopped["pid"] == sibling["pid"], stopped
            assert second.read_text().splitlines() == [str(sibling["pid"])]
            if exit_while_down:
                assert stopped["exitCode"] == 7 and stopped["finishedAt"], stopped
                print("PASS recovered exit status of a command that finished while Core was down")
                verify_goal(api, fixture, worker_id)
                command = fixture.worker_command
                worker_receipt = root / "crash-test/runtime/processes" / (command["processId"] + ".json")
                assert not json.loads(worker_receipt.read_text(encoding="utf-8")).get("finishedAt")
                result = api("projects/probe/emergency-stop", {})
                assert not result.get("warnings"), result.get("warnings")
                assert json.loads(worker_receipt.read_text(encoding="utf-8")).get("finishedAt"), "Worker command survived stop"
                assert (root / "worker-starts").read_text().splitlines() == [str(command["pid"])]
                print("PASS emergency stop reached the recovered project command")
            else:
                print("PASS stopped the second command independently")
            assert tool("status", processId=created["processId"])["running"]
            finish.touch()
            deadline = time.monotonic() + 10
            while resumed["running"] and time.monotonic() < deadline:
                time.sleep(0.3)
                resumed = tool("status", processId=created["processId"])
            assert resumed["exitCode"] == 7, resumed
            if capture:
                tail = tool("wait", processId=created["processId"], timeoutMs=1000)["outputTail"]
                assert tail.splitlines() == ["before-crash", "after-crash"], tail
                print("PASS captured output from both sides of the crash")
            assert marker.read_text().splitlines() == [str(created["pid"])], "Child ran more than once"
            print(f"PASS one launch, same processId and PID {created['pid']}, exit 7, recovered in {elapsed:.2f}s")
            if fixture:
                if not exit_while_down:
                    verify_goal(api, fixture, worker_id)
                project = root / "crash-test" / "projects" / "probe"
                report = measure(project)
                assert report["tasks_with_worker"] == 2 and report["distinct_worker_attempts"] == 2, report
                assert report["tasks_with_user_status_change_after_start"] == int(fixture.interrupt_worker), report
                assert report["single_worker_done_without_user_status_change"] == (1 if fixture.interrupt_worker else 2), report
                assert report["ready_to_first_worker_samples"] == 2, report
                print(json.dumps(report, sort_keys=True))
        finally:
            (root / "release").touch()
            (root / "offline-release").touch()
            (root / "worker-release").touch()


class PickupFixture(GoalFixture):
    """Keep inputs identifiable even if the three released workers finish out of order."""

    def __init__(self, directory):
        super().__init__(False, directory, row_count=8)
        self.targets = {}

    def turn(self, body):
        if not body.get("tools"):
            return "No changes.", None
        return super().turn(body)

    def worker_target(self, body):
        # A random fixture ID is supplied as each card's title.
        messages = json.dumps(body["messages"])
        targets = [target for key, target in self.targets.items() if key in messages]
        assert len(targets) == 1, "Expected exactly one fixture ID in a worker request"
        return targets[0]


def exercise_pickup(api, fixture, project, version, pickup_window):
    def pickup(enabled):
        api("projects/probe", {"automaticTaskPickupEnabled": enabled, "autopilotSettings": {
            "enabled": True, "mode": "parallel", "defaultAgentId": "builder", "maxParallelTasks": 4,
            "canEditFiles": True, "canRunCommands": False
        }}, "PATCH")

    def board():
        if fixture.error:
            raise fixture.error
        return {task["id"]: task["status"] for task in api("projects/probe")["tasks"]}

    def settled(task_id):
        # Both versions write this lifecycle stage after persisting the terminal
        # worker event. The task update tool can set Done before that happens.
        log = project / ".meta" / f"task-{task_id}.log"
        return log.exists() and any(
            line.partition("] ")[2].startswith(f"stage=status_synced task={task_id} ")
            for line in log.read_text(encoding="utf-8").splitlines()
        )

    def move(task_id, status):
        api(f"projects/probe/tasks/{task_id}", {"status": status}, "PATCH")

    def enqueue():
        # Both versions record a PATCH transition, even if a create has no activity record.
        key = secrets.token_hex(16)
        project = api("projects/probe/tasks", {"title": key, "priority": "medium", "status": "blocked",
                                               "description": "Copy this JSON row to its output file."})
        task_id = next(task["id"] for task in project["tasks"] if task["title"] == key)
        fixture.targets[key] = (len(fixture.targets) + 1, task_id)
        move(task_id, "ready")
        return task_id

    def observe(ids, started):
        statuses = board()
        while time.monotonic() - started < pickup_window and any(statuses[task] == "ready" for task in ids):
            time.sleep(0.1)
            statuses = board()
        # Freeze the pickup result at the cutoff. Give those workers time to
        # finish their tools under load, without crediting any later pickup.
        picked = {task for task in ids if statuses[task] != "ready"}
        pickup_elapsed = time.monotonic() - started
        while time.monotonic() - started < pickup_window + 30 and not all(
            statuses[task] == "done" and settled(task) for task in picked
        ):
            time.sleep(0.1)
            statuses = board()
        statuses = board()
        completed = {task for task in ids if statuses[task] == "done"}
        assert completed == picked, (picked, statuses)
        print(f"{version} picked up {len(picked)}/{len(ids)} by {pickup_elapsed:.2f}s, "
              f"completed {len(completed)}/{len(ids)} by {time.monotonic() - started:.2f}s")
        for row, task_id in fixture.targets.values():
            if task_id not in ids:
                continue
            output = fixture.directory / f"row-{row}.json"
            if task_id in completed:
                assert settled(task_id), f"{task_id} did not receive a terminal worker event"
                assert fixture.writes.count(row) == 1
                assert json.loads(output.read_text(encoding="utf-8")) == fixture.rows[row - 1]
            else:
                assert statuses[task_id] == "ready" and not output.exists(), statuses
        return completed

    pickup(True)
    control_started = time.monotonic()
    control = enqueue()
    control_done = observe([control], control_started)
    assert control_done == {control}, f"{version} failed the unpaused control"
    pickup(False)
    batch = [enqueue() for _ in range(3)]
    paused = board()
    assert all(paused[task] == "ready" for task in batch), paused
    resumed_at = time.monotonic()
    pickup(True)
    completed = observe(batch, resumed_at)
    # Prevent old test cards from being picked up during the upgrade.
    pickup(False)
    for task in set(batch) - completed:
        move(task, "cancelled")
    return 1 + len(completed)


def wait_for_history(project, earliest):
    # Use the same timestamps as the report. A quick batch can finish before
    # the final Ready transition has five seconds of recorded follow-up.
    last_ready = max(
        timestamp(entry["createdAt"])
        for path in (project / ".meta").glob("task-activities-*.json")
        for entry in records(path)
        if entry["field"] == "status" and entry.get("newValue") == "ready"
    )
    boundary = max(earliest, datetime.now(timezone.utc), last_ready + timedelta(seconds=5))
    # History timestamps have one-second precision and the cutoff is exclusive.
    cutoff = boundary.replace(microsecond=0) + timedelta(seconds=1)
    while (remaining := (cutoff - datetime.now(timezone.utc)).total_seconds()) > 0:
        time.sleep(remaining)
    return cutoff


def check_rollout(baseline, executable, root, fixture, pickup_window):
    print(f"Pickup window: {pickup_window}s per batch, completion deadline: {pickup_window + 30}s")
    project = root / "crash-test" / "projects" / "probe"
    started = datetime.now(timezone.utc).replace(microsecond=0)
    with running_core(baseline, root, fixture) as (api, _, _, _):
        create_project(api, fixture)
        before = exercise_pickup(api, fixture, project, "Baseline", pickup_window)
    rollout = wait_for_history(project, started)
    with running_core(executable, root, fixture) as (api, _, _, _):
        after = exercise_pickup(api, fixture, project, "Candidate", pickup_window)
    # Equal windows must include the first control even if the second run is faster.
    until = wait_for_history(project, rollout + (rollout - started))
    result = compare(project, rollout, until=until)
    print(json.dumps(result, sort_keys=True))
    for period, count in (("before", before), ("after", after)):
        stats = result[period]
        assert stats["first_ready_with_5s_followup"] == 4, stats
        assert stats["ready_to_done_without_user_status_change"] == count, stats
        assert stats["tasks_with_worker"] == stats["distinct_worker_attempts"] == count, stats
    assert after == 4, "Expected all four candidate tasks to complete"
    if baseline == executable:
        assert before == after, "Identical builds produced different completion counts"
    print("PASS report matches the exported files across the workspace upgrade")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--process-only", action="store_true", help="Skip the local model and goal scenario")
    modes.add_argument("--interrupt-worker", action="store_true", help="Stop after the second worker saved its result")
    modes.add_argument("--compare-with", type=Path, metavar="BASELINE",
                       help="Compare pickup and completion across two local Core binaries in one disposable workspace")
    parser.add_argument("--pickup-window", type=int, metavar="SECONDS",
                        help="Observe pickup with --compare-with (default 10 seconds, use 90 to include a maintenance sweep)")
    args = parser.parse_args()
    if args.pickup_window is not None:
        if not args.compare_with:
            parser.error("--pickup-window requires --compare-with")
        if args.pickup_window <= 0:
            parser.error("--pickup-window must be positive")
    with tempfile.TemporaryDirectory(prefix="sloppy-recovery-") as directory:
        root = Path(directory).resolve()
        fixture = None
        if args.compare_with:
            fixture = PickupFixture(root / "export")
        elif not args.process_only:
            fixture = GoalFixture(args.interrupt_worker, root / "export")
        if fixture:
            threading.Thread(target=fixture.serve_forever, daemon=True).start()
        try:
            executable = args.executable.resolve(strict=True)
            if args.compare_with:
                check_rollout(args.compare_with.resolve(strict=True), executable, root, fixture, args.pickup_window or 10)
            else:
                check(executable, root, fixture)
        except Exception:
            for log in [root / "core.log", *(root / "crash-test/logs").glob("*.log")]:
                if log.exists():
                    lines = log.read_text(encoding="utf-8", errors="replace").splitlines()
                    diagnostic = [line[:230] for line in lines
                                  if "ERROR" in line or "WARN" in line or line.startswith("sloppy fatal signal")]
                    if diagnostic:
                        print("\n".join(diagnostic)[-500:], file=sys.stderr)
            raise
        finally:
            if fixture:
                fixture.crashed.set()
                fixture.shutdown()
                fixture.server_close()
