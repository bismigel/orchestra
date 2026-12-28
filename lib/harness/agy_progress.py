#!/usr/bin/env python3
"""Read agy's ``--output-format stream-json`` event log via stream_progress."""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stream_progress as sp  # noqa: E402

NEEDLES = ('"init"', '"step_update"', '"result"')
EDIT_TOOLS = frozenset({
    "replace_file_content",
    "multi_replace_file_content",
    "write_to_file",
    "sed_file",
    "edit",
    "write",
    "notebook_edit",
})
PATH_TOOLS = frozenset({
    "read_file",
    "view_file",
    "list_dir",
    "replace_file_content",
    "multi_replace_file_content",
    "write_to_file",
    "sed_file",
    "edit",
    "write",
})


def _tool_target_and_files(tool, params, cwd):
    if not isinstance(params, dict):
        return "", set()
    if tool in ("run_command", "bash"):
        cmd = params.get("CommandLine") or params.get("command") or ""
        if isinstance(cmd, str):
            return sp.clean_bash_command(cmd, cwd), sp.files_from_command(cmd, cwd)
        return "", set()
    for key in ("Path", "TargetFile", "AbsolutePath", "DirectoryPath", "SearchPath", "path"):
        val = params.get(key)
        if isinstance(val, str) and val:
            rel = sp.strip_cwd(val, cwd)
            files = {rel} if tool in PATH_TOOLS else set()
            return rel, files
    for val in params.values():
        if isinstance(val, str) and val:
            return sp.cut(sp.collapse(val)), set()
    return "", set()


def parse_event(line, cwd):
    """Translate one agy stream-json line into stream_progress records."""
    if not any(n in line for n in NEEDLES):
        return []
    try:
        ev = json.loads(line)
    except ValueError:
        return []
    if not isinstance(ev, dict):
        return []
    kind = ev.get("event")
    if kind == "init":
        init = ev.get("init") or {}
        if isinstance(init.get("cwd"), str) and init["cwd"]:
            return [{"type": "cwd", "cwd": init["cwd"]}]
        return []
    if kind == "step_update":
        su = ev.get("step_update") or {}
        stype = su.get("step_type")
        state = su.get("state")
        if stype == "tool" and state == "ACTIVE":
            tool = su.get("tool_name") or ""
            info = su.get("tool_info") or {}
            params = info.get("parameters") or {}
            target, files = _tool_target_and_files(tool, params, cwd)
            return [{
                "type": "tool",
                "name": tool,
                "target": target,
                "files": files,
                "edited": tool in EDIT_TOOLS,
            }]
        if stype == "agent_response" and state == "DONE":
            return [{"type": "response", "cost": 0.0, "truncated": False}]
        return []
    if kind == "result":
        return [
            {"type": "turn_end", "cost": 0.0, "truncated": False},
            {"type": "end"},
        ]
    return []


if __name__ == "__main__":
    sys.exit(sp.run(parse_event))
