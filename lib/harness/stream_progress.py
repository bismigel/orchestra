#!/usr/bin/env python3
"""Shared live-progress, cost/call cap, and read-only loop guard for JSON-stream harnesses.

Harness-specific adapters (``agy_progress.py``, ``vibe_progress.py``) pass a ``parse_event(line, cwd)``
function that translates one raw log line into a list of normalized event dicts:
  - {"type": "cwd", "cwd": str}
  - {"type": "tool", "name": str, "target": str, "files": set[str], "edited": bool}
  - {"type": "response", "cost": float, "truncated": bool}
  - {"type": "turn_end", "cost": float, "truncated": bool}
  - {"type": "compaction", "reason": str}
  - {"type": "end"}

Standard library only.
"""

import argparse
import json
import os
import re
import signal
import sys
import time

FILE_RE = re.compile(r'(?<![\w./-])(?:[\w.@+-]+/)*[\w.@+-]+\.[A-Za-z][A-Za-z0-9]{0,7}(?![\w./-])')


def collapse(text):
    """Collapse internal whitespace to single spaces."""
    return re.sub(r"\s+", " ", text).strip()


def cut(text):
    """Truncate a target summary to 72 characters."""
    return text if len(text) <= 72 else text[:71] + "\u2026"


def strip_cwd(path, cwd):
    """Make an absolute path under ``cwd`` relative to ``cwd``."""
    if cwd and path.startswith(cwd + "/"):
        return path[len(cwd) + 1:]
    return path


def files_from_command(command, cwd):
    """Extract normalized file-like tokens from a shell command string."""
    if not isinstance(command, str):
        return set()
    return {strip_cwd(m, cwd) for m in FILE_RE.findall(command)}


def clean_bash_command(command, cwd):
    """Normalize a shell command string and strip redundant ``cd <cwd> &&`` prefixes."""
    command = collapse(command)
    if cwd:
        command = re.sub(r"^cd\s+['\"]?" + re.escape(cwd) + r"/?['\"]?\s*(&&|;)\s*", "", command)
    return cut(command)


def elapsed_text(seconds):
    """Format elapsed seconds as MM:SS or H:MM:SS."""
    seconds = max(0, int(seconds))
    hours, rest = divmod(seconds, 3600)
    minutes, secs = divmod(rest, 60)
    if hours:
        return f"{hours}:{minutes:02d}:{secs:02d}"
    return f"{minutes:02d}:{secs:02d}"


def _alive(pid):
    if pid <= 0:
        return True
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def cmd_snapshot(path, parse_event):
    """Print one JSON summary object over an entire event log."""
    try:
        last_activity = int(os.path.getmtime(path))
        events = open(path, "r", encoding="utf-8", errors="replace")
    except OSError:
        return 1
    tool_calls = turns = responses = 0
    cost = 0.0
    compactions = 0
    compaction_reasons = []
    truncations = 0
    last_action = ""
    files_touched = []
    seen = set()
    cwd = ""
    with events:
        for line in events:
            for item in parse_event(line, cwd):
                kind = item.get("type")
                if kind == "cwd" and item.get("cwd"):
                    cwd = item["cwd"]
                elif kind == "tool":
                    tool_calls += 1
                    name = item.get("name") or ""
                    target = item.get("target") or ""
                    last_action = f"{name} {target}".strip()
                    if item.get("edited"):
                        for f in item.get("files") or ():
                            if f and f not in seen:
                                seen.add(f)
                                files_touched.append(f)
                elif kind == "response":
                    responses += 1
                    cost += float(item.get("cost") or 0.0)
                    if item.get("truncated"):
                        truncations += 1
                elif kind == "turn_end":
                    turns += 1
                elif kind == "compaction":
                    compactions += 1
                    compaction_reasons.append(str(item.get("reason") or "?"))
    print(json.dumps({
        "tool_calls": tool_calls,
        "turns": turns,
        "responses": responses,
        "cost": round(cost, 6),
        "compactions": compactions,
        "compaction_reasons": compaction_reasons,
        "truncations": truncations,
        "last_action": last_action,
        "last_activity": last_activity,
        "files_touched": files_touched,
    }))
    return 0


def cmd_tail(path, count, parse_event):
    """Print the last ``count`` tool calls from an event log."""
    try:
        events = open(path, "r", encoding="utf-8", errors="replace")
    except OSError:
        return 1
    lines = []
    cwd = ""
    with events:
        for line in events:
            for item in parse_event(line, cwd):
                if item.get("type") == "cwd" and item.get("cwd"):
                    cwd = item["cwd"]
                elif item.get("type") == "tool":
                    name = item.get("name") or ""
                    target = item.get("target") or ""
                    lines.append(f"{name:<6} {target}".rstrip())
    for line in lines[-count:]:
        print(line)
    return 0


class Follower:
    """Tail an event log and enforce optional cost, call, and read-only loop caps."""

    def __init__(self, path, task, start, heartbeat, poll, max_cost, kill_pid, flag, quiet, parent,
                 max_calls, loop_turns, parse_event):
        self.path = path
        self.task = task
        self.start = start
        self.heartbeat = heartbeat
        self.poll = poll
        self.max_cost = max_cost
        self.kill_pid = kill_pid
        self.flag = flag
        self.quiet = quiet
        self.parent = parent if parent > 0 else os.getppid()
        self.max_calls = max_calls
        self.loop_turns = loop_turns
        self.parse_event = parse_event
        self.calls = 0
        self.cost = 0.0
        self.compactions = 0
        self.truncations = 0
        self.tripped = False
        self.turn_edited = False
        self.turn_files = set()
        self.ro_streak = 0
        self.ro_files = set()
        self.last_tool = start
        self.last_beat = start
        self.stop = False
        self.done = False
        self.ended = False
        self.buffer = ""
        self.cwd = ""

    def on_term(self, _signum, _frame):
        self.stop = True

    def elapsed(self):
        return elapsed_text(time.time() - self.start)

    def emit(self, line, always=False):
        if self.quiet and not always:
            return
        try:
            sys.stdout.write(line + "\n")
            sys.stdout.flush()
        except BrokenPipeError:
            self.stop = True

    def write_flag(self, text):
        if self.flag:
            try:
                with open(self.flag, "w", encoding="utf-8") as f:
                    f.write(text)
            except OSError:
                pass

    def stop_run(self):
        if self.kill_pid > 0:
            try:
                os.kill(self.kill_pid, signal.SIGTERM)
            except OSError:
                pass

    def check_calls(self):
        if self.tripped or self.max_calls <= 0 or self.calls <= self.max_calls:
            return
        self.tripped = True
        self.emit(f"{self.task} {self.elapsed()} \u25a0 over call limit: {self.calls} > {self.max_calls}, stopping the run",
                  always=True)
        self.write_flag(f"calls {self.calls} {self.max_calls}\n")
        self.stop_run()

    def check_budget(self):
        if self.tripped or self.max_cost <= 0 or self.cost <= self.max_cost:
            return
        self.tripped = True
        self.emit(f"{self.task} {self.elapsed()} \u25a0 over budget: ${self.cost:.4f} > ${self.max_cost:.4f}, stopping the run",
                  always=True)
        self.write_flag(f"cost {self.cost:.6f} {self.max_cost:.6f}\n")
        self.stop_run()

    def check_loop(self):
        if self.tripped or self.loop_turns <= 0:
            return
        if self.turn_edited or not self.turn_files or len(self.turn_files) > 2:
            self.ro_streak = 0
            self.ro_files = set()
        else:
            self.ro_streak += 1
            self.ro_files |= self.turn_files
            if self.ro_streak >= self.loop_turns and len(self.ro_files) <= 2:
                self.tripped = True
                files = ", ".join(sorted(self.ro_files))
                self.emit(f"{self.task} {self.elapsed()} \u25a0 looping: {self.ro_streak} turns without edits on {files}, stopping the run",
                          always=True)
                self.write_flag(f"loop {self.ro_streak} {files}\n")
                self.stop_run()
        self.turn_edited = False
        self.turn_files = set()

    def handle(self, line):
        for item in self.parse_event(line, self.cwd):
            kind = item.get("type")
            if kind == "cwd" and item.get("cwd"):
                self.cwd = item["cwd"]
            elif kind == "tool":
                self.calls += 1
                now = time.time()
                self.last_tool = now
                self.last_beat = now
                name = item.get("name") or ""
                target = item.get("target") or ""
                if item.get("edited"):
                    self.turn_edited = True
                self.turn_files |= set(item.get("files") or ())
                self.emit(f"{self.task} {self.elapsed()} {name:<6} {target}".rstrip())
                self.check_calls()
            elif kind == "response":
                self.cost += float(item.get("cost") or 0.0)
                if item.get("truncated"):
                    self.truncations += 1
                self.check_budget()
            elif kind == "turn_end":
                self.check_loop()
            elif kind == "compaction":
                self.compactions += 1
                self.emit(f"{self.task} {self.elapsed()} \u27f3 compacted ({item.get('reason') or '?'})")
            elif kind == "end":
                self.ended = True

    def drain(self, events):
        chunk = events.read()
        if chunk:
            self.buffer += chunk
            while "\n" in self.buffer:
                line, self.buffer = self.buffer.split("\n", 1)
                self.handle(line + "\n")

    def finish(self):
        if self.done:
            return
        self.done = True
        self.emit(f"{self.task} {self.elapsed()} \u25a0 done: {self.calls} tool calls"
                  + (f", {self.compactions} compactions" if self.compactions else "")
                  + (f", {self.truncations} truncated" if self.truncations else ""))

    def run(self):
        signal.signal(signal.SIGTERM, self.on_term)
        while not os.path.exists(self.path):
            if self.stop:
                self.finish()
                return 0
            time.sleep(self.poll)
        try:
            events = open(self.path, "r", encoding="utf-8", errors="replace")
        except OSError:
            self.finish()
            return 0
        with events:
            while True:
                self.drain(events)
                if self.ended:
                    break
                if self.stop:
                    self.drain(events)
                    break
                now = time.time()
                if now - self.last_beat >= self.heartbeat:
                    quiet = int(now - self.last_tool)
                    self.emit(f"{self.task} {self.elapsed()} \u2026 quiet for {quiet}s")
                    self.last_beat = now
                if not _alive(self.parent):
                    self.finish()
                    return 0
                time.sleep(self.poll)
        self.finish()
        return 0


def build_parser():
    parser = argparse.ArgumentParser(description="Read a harness JSON event log.")
    sub = parser.add_subparsers(dest="command", required=True)

    follow = sub.add_parser("follow", help="print one line per tool call as the log grows")
    follow.add_argument("events")
    follow.add_argument("--task", required=True)
    follow.add_argument("--start", required=True, type=float)
    follow.add_argument("--heartbeat", type=float, default=60.0)
    follow.add_argument("--poll", type=float, default=0.5)
    follow.add_argument("--max-cost", type=float, default=0.0)
    follow.add_argument("--kill", type=int, default=0)
    follow.add_argument("--max-calls", type=int, default=0)
    follow.add_argument("--loop-turns", type=int, default=0)
    follow.add_argument("--parent", type=int, default=0)
    follow.add_argument("--flag", default="")
    follow.add_argument("--quiet", action="store_true")

    snapshot = sub.add_parser("snapshot", help="one JSON object summarising the log")
    snapshot.add_argument("events")

    tail = sub.add_parser("tail", help="the last few tool calls")
    tail.add_argument("events")
    tail.add_argument("--lines", type=int, default=6)
    return parser


def run(parse_event, argv=None):
    """CLI entrypoint parameterized by a harness-specific ``parse_event`` callable."""
    args = build_parser().parse_args(argv)
    if args.command == "snapshot":
        return cmd_snapshot(args.events, parse_event)
    if args.command == "tail":
        return cmd_tail(args.events, args.lines, parse_event)
    follower = Follower(args.events, args.task, args.start, args.heartbeat, args.poll,
                        args.max_cost, args.kill, args.flag, args.quiet, args.parent,
                        args.max_calls, args.loop_turns, parse_event)
    return follower.run()
