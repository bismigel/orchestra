#!/usr/bin/env python3
"""Classify a worker run's first turn from its pi event log.

Usage: provider_error.py <events.jsonl>

Prints ONE tab-separated line when the run died at the FIRST turn with a provider error:

    <status>\t<conflict 1|0>\t<message>

and nothing when it did not (a tool ran, or no assistant error was recorded).

`conflict` is the narrow retry decision from bismigel/orchestra#85: the body names `enable_thinking` or
`reasoning_effort`, and it arrives as a **400** or a **500**. The 500 half is measured, not defensive: llama.cpp
raises inside the chat template when a lane forces `enable_thinking=false` and the client sends a thinking level, and
the gateway reports that as `500 ... Jinja Exception: Conflicting thinking settings: enable_thinking=...`
(2026-12-15, the A4500 lane). A caller cannot learn anything from a 500 there, and the #85 retry is exactly the right
answer, so it fires. A 404, a transport error, or a 5xx whose body does not name the setting is still NOT a thinking
conflict and must not retry.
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
    conflict = status in ("400", "500") and bool(re.search(r"enable_thinking|reasoning_effort", error, re.I))
    return {"status": status, "conflict": conflict, "message": " ".join(error.split())}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: provider_error.py <events.jsonl>")
    result = classify(sys.argv[1])
    if result:
        print("%s\t%d\t%s" % (result["status"], 1 if result["conflict"] else 0, result["message"]))
