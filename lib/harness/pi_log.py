#!/usr/bin/env python3
"""pi_log: keep the event log a log, not a transcript of every token.

pi writes one `message_update` per streaming delta - a thinking delta, a text delta, a tool-call delta. On a fast local
lane that is thousands of lines a second: a 13-minute run on the old `qwen4xtx` profile wrote 169 MB, and the follower reading it took a
laptop to a load average of 146.

Nothing downstream needs them. The card, the usage totals, the model list, `review` and `snapshot` read `message_end`,
`tool_execution_*`, `turn_*` and the compaction events; the progress reader only needs to know that *something* happened,
and `message_start` already says that once per turn. So this filter drops the deltas and passes every other line through
untouched, byte for byte.

It sits outside the sandbox, reading the harness's stdout from a FIFO, so a worker cannot alter it and nothing has to be
copied into the sandbox.

  pi_log.py --out <file> [--max-mb 64] [--keep-deltas 0] < <fifo>

Exit: the filter's own status is always 0 - the harness's status belongs to `timeout`, which the worker waits on. On
SIGTERM (a timeout, Ctrl-C) it stops writing and exits; the writer sees a closed pipe and dies with it.
"""
import argparse
import os
import signal
import sys

DELTA = b'"message_update"'


def main(argv):
    ap = argparse.ArgumentParser(prog="pi_log")
    ap.add_argument("--out", required=True)
    ap.add_argument("--max-mb", type=float, default=float(os.environ.get("ORCHESTRA_LOG_MAX_MB", "64")))
    ap.add_argument("--keep-deltas", type=int, default=int(os.environ.get("ORCHESTRA_LOG_KEEP_DELTAS", "0")))
    a = ap.parse_args(argv)

    cap = int(a.max_mb * 1024 * 1024) if a.max_mb > 0 else 0
    stopped = [False]

    def on_term(signum, _frame):
        stopped[0] = True  # the writer is going away; finish the current line and leave

    signal.signal(signal.SIGTERM, on_term)
    signal.signal(signal.SIGINT, on_term)

    written = 0
    deltas = 0
    kept = 0
    truncated = False
    with open(a.out, "wb", buffering=0) as out:
        for line in sys.stdin.buffer:
            if stopped[0]:
                break
            if DELTA in line:
                deltas += 1
                if kept >= a.keep_deltas:
                    continue
                kept += 1
            if cap and written + len(line) > cap:
                if not truncated:
                    out.write(b'{"type":"log_truncated","max_mb":%d}\n' % int(a.max_mb))
                    written += 60
                    truncated = True
                continue  # keep draining so the writer never blocks on a full pipe
            out.write(line)
            written += len(line)
        if deltas:
            sys.stderr.write("pi_log: dropped %d streaming delta(s), kept %d, log %.1f MB%s\n"
                             % (deltas, kept, written / 1048576.0, " (truncated)" if truncated else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))