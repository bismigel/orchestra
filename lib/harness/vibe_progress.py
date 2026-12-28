#!/usr/bin/env python3
"""Read Vibe's ``--output streaming`` event log via stream_progress."""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stream_progress as sp  # noqa: E402

NEEDLES = ('"type":"effect"', '"type": "effect"', '"role":"assistant"', '"role": "assistant"',
           '"orchestra_vibe_summary"')
EDIT_TOOLS = frozenset({
    "file_system.edit",
    "file_system.write_file",
    "edit",
    "write_file",
})
PATH_TOOLS = frozenset({
    "file_system.read_file",
    "file_system.edit",
    "file_system.write_file",
    "read_file",
    "edit",
    "write_file",
})


def _tool_target_and_files(tool, args, cwd):
    if not isinstance(args, dict):
        return "", set()
    if tool in ("file_system.bash", "bash"):
        cmd = args.get("command") or ""
        if isinstance(cmd, str):
            return sp.clean_bash_command(cmd, cwd), sp.files_from_command(cmd, cwd)
        return "", set()
    for key in ("filePath", "file_path", "path"):
        val = args.get(key)
        if isinstance(val, str) and val:
            rel = sp.strip_cwd(val, cwd)
            files = {rel} if tool in PATH_TOOLS else set()
            return rel, files
    for val in args.values():
        if isinstance(val, str) and val:
            return sp.cut(sp.collapse(val)), set()
    return "", set()


def parse_event(line, cwd):
    """Translate one Vibe streaming JSON line into stream_progress records."""
    if not any(n in line for n in NEEDLES):
        return []
    try:
        ev = json.loads(line)
    except ValueError:
        return []
    if not isinstance(ev, dict):
        return []
    etype = ev.get("type")
    if etype == "effect":
        detail = ev.get("detail") or {}
        tool = detail.get("toolName") or ev.get("title") or ""
        short = tool.split(".")[-1] if "." in tool else tool
        args = detail.get("input") or {}
        target, files = _tool_target_and_files(tool, args, cwd)
        return [{
            "type": "tool",
            "name": short,
            "target": target,
            "files": files,
            "edited": tool in EDIT_TOOLS,
        }]
    if etype == "message" and ev.get("role") == "assistant":
        return [
            {"type": "response", "cost": 0.0, "truncated": False},
            {"type": "turn_end", "cost": 0.0, "truncated": False},
        ]
    if etype == "orchestra_vibe_summary":
        return [{"type": "end"}]
    return []


if __name__ == "__main__":
    sys.exit(sp.run(parse_event))
