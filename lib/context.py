"""orchestra context: one local bundle of the planning pack for a task.

Reads the architecture hard rules, the decisions the task spec cites, the latest lessons and the scout findings, and
prints a single Markdown document (or writes it to --out). It is the local, no-network half of proposal 0005.

Pure local read: no network, no subprocess, no git. Nothing is written outside --out. Exit 0 when there is nothing to
bundle (stdout stays empty and a pre-existing --out file is removed); exit 2 only on a usage error.
"""
import argparse
import glob
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import task_lint  # noqa: E402  (same directory; imported, never edited)

DEFAULT_MAX_BYTES = 6000
LESSON_LIMIT = 20
SCOUT_LINE_LIMIT = 30
PROVENANCE = ("Bundled by orchestra from the planning pack; the task spec is separate. "
              "The repository's rules override this file.")
TRUNCATION = "\n[context truncated at %d bytes; see docs/plan/ and the scout report for the rest]\n"


NOTES_MAX_CHARS = 6000   # ~800 words of curated notes; the worker is told to keep it under that


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def load_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def heading(line):
    """(level, title) for a Markdown heading line, or (0, '') for anything else."""
    m = re.match(r"^(#{1,6})\s+(.*?)\s*$", line)
    return (len(m.group(1)), m.group(2)) if m else (0, "")


def body_until_heading(lines, start, level):
    body = []
    for line in lines[start + 1:]:
        next_level, _ = heading(line)
        if next_level and next_level <= level:
            break
        body.append(line)
    return "\n".join(body).strip("\n")


def hard_rules(path):
    lines = read_text(path).splitlines()
    for i, line in enumerate(lines):
        level, title = heading(line)
        if level in (2, 3) and re.search(r"hard rules", title, re.I):
            text = body_until_heading(lines, i, level)
            if text.strip():
                return text
    return ""


def cited_ids(text):
    seen = []
    for match in re.finditer(r"\b([DV]\d+)\b", text):
        if match.group(1) not in seen:
            seen.append(match.group(1))
    return seen


def decision_chunks(path, ids):
    lines = read_text(path).splitlines()
    if not lines:
        return ""
    chosen = {}
    for decision_id in ids:
        row = None
        for i, line in enumerate(lines):
            if re.match(r"^\|\s*" + re.escape(decision_id) + r"\s*\|", line):
                row = (i, line.strip())
                break
        block = None
        for i, line in enumerate(lines):
            level, title = heading(line)
            if level in (2, 3, 4) and re.match(re.escape(decision_id) + r"\b", title):
                body = body_until_heading(lines, i, level)
                block = (i, (line + "\n" + body).strip("\n") if body else line.strip())
                break
        if row is not None:
            chosen[decision_id] = row
        elif block is not None:
            chosen[decision_id] = block
    chunks = [chosen[key][1] for key in sorted(chosen, key=lambda k: chosen[k][0])]
    return "\n\n".join(chunk for chunk in chunks if chunk.strip())


def is_separator(line):
    return bool(re.match(r"^\|?[\s:|-]+\|?\s*$", line)) and "-" in line


def lessons(path):
    lines = read_text(path).splitlines()
    entries = []
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith("- "):
            chunk = [line]
            i += 1
            while i < len(lines) and lines[i].strip() and (lines[i].startswith(" ") or lines[i].startswith("\t")):
                chunk.append(lines[i])
                i += 1
            entries.append("\n".join(chunk))
            continue
        if line.startswith("|"):
            following = lines[i + 1] if i + 1 < len(lines) else ""
            if is_separator(line) or (is_separator(following) and "-" in following):
                i += 1
                continue
            entries.append(line.rstrip())
        i += 1
    return "\n".join(entries[-LESSON_LIMIT:])


def short(value, limit=110):
    text = " ".join(str("" if value is None else value).split())
    return text if len(text) <= limit else text[:limit - 1] + "\u2026"


def compact(path, text):
    path = short(path)
    text = short(text)
    return f"{path} \u2014 {text}" if text else path


def scout_entries(value):
    return [entry for entry in value if isinstance(entry, dict)] if isinstance(value, list) else []


def scout(repo, task):
    repo = os.path.abspath(repo)
    path = os.path.join(os.path.dirname(repo), os.path.basename(repo) + "-worktrees",
                        ".scout", task, "scout.json")
    data = load_json(path)
    if not isinstance(data, dict):
        return ""
    lines = []
    for entry in scout_entries(data.get("files_to_change")):
        line = compact(entry.get("path"), entry.get("why"))
        if line:
            lines.append(line)
    for entry in scout_entries(data.get("tests_affected")):
        line = compact(entry.get("path"), entry.get("test"))
        if line:
            lines.append(line)
    for entry in scout_entries(data.get("patterns")):
        line = compact(entry.get("path"), entry.get("what"))
        if line:
            lines.append(line)
    return "\n".join(lines[:SCOUT_LINE_LIMIT])


def find_spec(repo, task, spec):
    if spec:
        return spec if os.path.isfile(spec) else ""
    tasks_dir = os.environ.get("ORCHESTRA_TASKS_DIR", "docs/work/tasks")
    matches = sorted(glob.glob(os.path.join(repo, tasks_dir, task + "-*.md")))
    return matches[0] if matches else ""


def bundle(repo, task, spec_path, max_bytes, notes_path=""):
    if not spec_path:
        return ""
    spec_text = read_text(spec_path)
    if not spec_text:
        return ""
    try:
        front_matter, _sections = task_lint.parse(spec_path)
    except (OSError, ValueError, IndexError):
        front_matter = {}
    title = front_matter.get("title") or task

    sections = []
    # The ledger: what the previous round learned, curated by the worker itself. GVS5H (arXiv 2608.26480) attributes
    # its gain to decomposition and persistent context, and keeps the notes bounded by REWRITING them each round -
    # delete what is superseded - rather than letting a harness compact them involuntarily. First section, because a
    # continuing round needs it more than it needs the architecture rules again.
    if notes_path:
        notes = read_text(notes_path).strip()
        if notes:
            sections.append(("Notes from the previous round", notes[:NOTES_MAX_CHARS]))
    rules = hard_rules(os.path.join(repo, "docs", "plan", "architecture.md"))
    if rules:
        sections.append(("Hard rules", rules))
    decisions = decision_chunks(os.path.join(repo, "docs", "plan", "decisions.md"),
                                cited_ids(spec_text))
    if decisions:
        sections.append(("Decisions", decisions))
    lesson_text = lessons(os.path.join(repo, "docs", "work", "lessons.md"))
    if lesson_text.strip():
        sections.append(("Lessons", lesson_text))
    scout_text = scout(repo, task)
    if scout_text.strip():
        sections.append(("Scout", scout_text))
    if not sections:
        return ""

    parts = [f"# Task context: {task} \u2014 {title}", "", PROVENANCE, ""]
    for name, text in sections:
        parts += [f"## {name}", "", text.rstrip(), ""]
    data = "\n".join(parts).encode("utf-8")
    if len(data) <= max_bytes:
        return data.decode("utf-8")

    marker = (TRUNCATION % max_bytes).encode("utf-8")
    room = max(0, max_bytes - len(marker))
    head = data[:room]
    cut = head.rfind(b"\n")
    if cut >= 0:
        head = head[:cut + 1]
    else:
        head = b""
    return (head + marker).decode("utf-8")


def main(argv):
    ap = argparse.ArgumentParser(prog="orchestra-context")
    ap.add_argument("--repo", required=True, help="the main checkout (the planning pack lives here)")
    ap.add_argument("--task", required=True, help="task id")
    ap.add_argument("--spec", default="", help="task spec (default: the first matching task-board file)")
    ap.add_argument("--out", default="", help="write the bundle here (default: stdout)")
    ap.add_argument("--max-bytes", type=int, default=DEFAULT_MAX_BYTES, help="output cap in bytes (default 6000)")
    a = ap.parse_args(argv)
    if a.max_bytes < 1:
        ap.error("--max-bytes must be positive")

    repo = os.path.abspath(a.repo)
    spec_path = find_spec(repo, a.task, a.spec)
    notes_path = os.path.join(os.path.dirname(os.path.abspath(a.out)), "notes.md") if a.out else ""
    text = bundle(repo, a.task, spec_path, a.max_bytes, notes_path)

    if a.out:
        if text:
            try:
                with open(a.out, "w", encoding="utf-8") as f:
                    f.write(text)
            except OSError as e:
                print(f"orchestra-context: cannot write {a.out}: {e}", file=sys.stderr)
                return 1
        else:
            try:
                os.remove(a.out)
            except OSError:
                pass
        return 0
    if text:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
