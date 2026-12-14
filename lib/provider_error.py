#!/usr/bin/env python3
"""Classify a worker run's first turn from its pi event log.

Usage: provider_error.py <events.jsonl>

Prints ONE tab-separated line when the run died at the FIRST turn with a provider error:

    <status>\t<conflict 1|0>\t<message>

and nothing when it did not (a tool ran, or no assistant error was recorded).

`conflict` is the narrow retry decision from bismigel/orchestra#85: HTTP **400** AND the body names
`enable_thinking` or `reasoning_effort`. A 500, a 404, or a 400 about something else is not a thinking conflict and
must not trigger the retry.
"""
import json
import re
import sys


def classify(path):
    tools = 0
    error = ""
    for line in open(path, errors="replace"):
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if event.get("type") == "tool_execution_start":
            tools += 1
        msg = event.get("message")
        if isinstance(msg, dict) and event.get("type") in ("message_end", "turn_end") and msg.get("role") == "assistant":
            text = msg.get("errorMessage") or ""
            if text and not error:
                error = text
        # Some harness failures only appear in agent_end's messages list.
        if not error and event.get("type") == "agent_end":
            for item in event.get("messages") or []:
                if isinstance(item, dict) and item.get("role") == "assistant" and item.get("errorMessage"):
                    error = item["errorMessage"]
                    break
    if tools or not error:
        return None
    match = re.search(r"\b([45]\d\d)\b", error)
    status = match.group(1) if match else ""
    conflict = status == "400" and bool(re.search(r"enable_thinking|reasoning_effort", error, re.I))
    return {"status": status, "conflict": conflict, "message": " ".join(error.split())}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: provider_error.py <events.jsonl>")
    result = classify(sys.argv[1])
    if result:
        print("%s\t%d\t%s" % (result["status"], 1 if result["conflict"] else 0, result["message"]))
