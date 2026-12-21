#!/usr/bin/env python3
"""orchestra clean: list the task worktrees that are safe to remove, and remove exactly those.

A candidate is a git worktree directly under --worktrees for --repo. Each one is classified (first match wins):

  running         .orchestra/run.json has a live pid: a worker is using it now
  dirty           untracked or modified files outside .orchestra/: work that is not in git
  landed          HEAD is an ancestor of --base, or every commit on the branch has an identical patch on --base
                  (cherry-picked or rebased): the task is on the base branch
  squash-landed   a commit on --base has the subject "<task>: ..."; only removed with --include-squashed
  open            anything else: unlanded, so it stays

Every directory under <worktrees>/.scout is a scout run and is removed unless its run.json has a live pid.

The per-task sandbox HOME (`<sandbox-home>/<repo>-<task>`) is a cache, not state: it was never removed, so 538 of them
had filled /mnt/dev to 100% and four workers died with ENOSPC mid-run (2026-12-21). With --sandbox-home, a home whose
worktree no longer exists (class `sandbox`) is listed with the worktrees and removed by --yes; --sweep-sandbox removes
those stale homes without asking, for a run to call. A home with a live worktree, or for another repository, is never
touched.

Nothing is changed without --yes. Before an entry is removed its runs, cost and outcome are appended to the --ledger
(JSON Lines); a record that cannot be written leaves the entry in place and counts as a failure. Removal uses
`git worktree remove` without --force, so git refuses anything it considers in use; branches, the main checkout and
remote-tracking state are never touched.
Exit 0 on success, 1 if archiving or a removal failed, 2 on a usage or repository error.
"""
import argparse, json, os, shutil, subprocess, sys

# python3 -I (safe path) does not put this script's directory on sys.path; history.py lives next to it.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import history  # noqa: E402


def git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True)


def pid_alive(path):
    """True only when path is JSON with a positive pid that os.kill(pid, 0) accepts."""
    try:
        with open(path, encoding="utf-8") as f:
            state = json.load(f)
        pid = int(state.get("pid", 0))
    except (OSError, ValueError, TypeError, AttributeError):
        return False
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    return True


def sandbox_base():
    """The sandbox-home directory: same rule as sandbox_home() in bin/orchestra-worker."""
    return os.environ.get("ORCHESTRA_SANDBOX_HOME") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"), "orchestra", "sandbox-home")


def rm_writable(path):
    """Remove a tree that may hold read-only Go module files (Go makes the module cache 0444/0555)."""
    for dp, dirs, files in os.walk(path):
        try:
            os.chmod(dp, 0o700)
        except OSError:
            pass
        for f in files:
            try:
                os.chmod(os.path.join(dp, f), 0o600)
            except OSError:
                pass
    shutil.rmtree(path)


def stale_sandbox_homes(worktrees, sandbox, repo_name):
    """Sandbox homes for this repository whose task worktree no longer exists: (task, path)."""
    out = []
    prefix = repo_name + "-"
    try:
        names = sorted(os.listdir(sandbox))
    except OSError:
        return out
    for name in names:
        if not name.startswith(prefix):
            continue
        task = name[len(prefix):]
        path = os.path.join(sandbox, name)
        if not os.path.isdir(path):
            continue
        if os.path.isdir(os.path.join(worktrees, task)):
            continue
        out.append((task, path))
    return out


def under_orchestra(path):
    return path.startswith(".orchestra/")


def dirty(worktree):
    """Any status line whose path is not under .orchestra/ (including both sides of a rename)."""
    result = git(worktree, "status", "--porcelain", "--untracked-files=all")
    if result.returncode != 0:
        return True   # cannot prove it clean: keep it rather than risk deleting work
    for line in result.stdout.splitlines():
        if len(line) < 4:
            continue
        paths = line[3:].split(" -> ") if " -> " in line[3:] else [line[3:]]
        for path in paths:
            path = path.strip()
            if path and not under_orchestra(path):
                return True
    return False


def classify(repo, worktree, task, base, include_squashed):
    """Return (class, action) for one task worktree."""
    if pid_alive(os.path.join(worktree, ".orchestra", "run.json")):
        return "running", "keep"
    if dirty(worktree):
        return "dirty", "keep"
    if git(worktree, "merge-base", "--is-ancestor", "HEAD", base).returncode == 0:
        return "landed", "remove"
    # Cherry-picked or rebased onto the base: every commit of the branch has an identical patch there.
    cherry = git(worktree, "cherry", base, "HEAD")
    marks = [line[:1] for line in cherry.stdout.splitlines() if line.strip()]
    if cherry.returncode == 0 and marks and all(m == "-" for m in marks):
        return "landed", "remove"
    subjects = git(repo, "log", "--format=%s", base)
    if subjects.returncode == 0 and any(s.startswith(task + ":") for s in subjects.stdout.splitlines()):
        return "squash-landed", "remove" if include_squashed else "keep (needs --include-squashed)"
    return "open", "keep"


def worktrees_under(repo, worktrees):
    """(task, path) for every worktree whose parent directory is exactly worktrees, main checkout excluded."""
    result = git(repo, "worktree", "list", "--porcelain")
    if result.returncode != 0:
        return []
    wanted = os.path.realpath(worktrees)
    paths = [line[len("worktree "):] for line in result.stdout.splitlines() if line.startswith("worktree ")]
    # git lists the main checkout first; the caller may also name a subdirectory of it as --repo.
    main = {os.path.realpath(paths[0])} if paths else set()
    top = git(repo, "rev-parse", "--show-toplevel")
    if top.returncode == 0:
        main.add(os.path.realpath(top.stdout.strip()))
    found = []
    for path in paths:
        real = os.path.realpath(path)
        if real in main or os.path.dirname(real) != wanted:
            continue
        found.append((os.path.basename(real), path))
    return found


def scout_dirs(worktrees):
    """(task, path) for every directory directly under worktrees/.scout."""
    root = os.path.join(worktrees, ".scout")
    if not os.path.isdir(root):
        return []
    found = []
    for name in sorted(os.listdir(root)):
        path = os.path.join(root, name)
        if os.path.isdir(path) and not os.path.islink(path):
            found.append((name, path))
    return found


def table(rows):
    head = ("TASK", "CLASS", "ACTION", "PATH")
    widths = [max([len(head[i])] + [len(r[i]) for r in rows]) for i in range(3)]
    fmt = "%%-%ds  %%-%ds  %%-%ds  %%s" % tuple(widths)
    print(fmt % head)
    for task, cls, action, path in rows:
        print(fmt % (task, cls, action, path))


def main():
    parser = argparse.ArgumentParser(description="remove the worktrees of landed orchestra tasks")
    parser.add_argument("--repo", required=True, help="the repository whose worktrees are cleaned")
    parser.add_argument("--worktrees", required=True, help="the directory holding one worktree per task")
    parser.add_argument("--base", required=True, help="the ref tasks land on (never fetched)")
    parser.add_argument("--yes", action="store_true", help="actually remove what the table marks remove")
    parser.add_argument("--include-squashed", action="store_true", help="also remove squash-landed tasks")
    parser.add_argument("--ledger", help="archive every removed entry here first (JSON Lines)")
    parser.add_argument("--sandbox-home", help="also list/remove sandbox homes whose worktree is gone (default: the standard cache dir)")
    parser.add_argument("--sweep-sandbox", action="store_true", help="remove stale sandbox homes for this repository and exit")
    args = parser.parse_args()
    if args.sweep_sandbox:
        sandbox = args.sandbox_home or sandbox_base()
        gone = stale_sandbox_homes(args.worktrees, sandbox, os.path.basename(args.repo.rstrip("/")))
        for task, path in gone:
            try:
                rm_writable(path)
                print("removed stale sandbox home %s" % task)
            except OSError as exc:
                print("could not remove sandbox home %s: %s" % (task, exc))
        return 0

    if git(args.repo, "rev-parse", "--git-dir").returncode != 0:
        sys.stderr.write("clean: not a git repository: %s\n" % args.repo)
        return 2
    base = git(args.repo, "rev-parse", "--short", args.base)
    if base.returncode != 0:
        sys.stderr.write("clean: base not resolvable: %s\n" % args.base)
        return 2
    short = base.stdout.strip()

    if not os.path.isdir(args.worktrees):
        print("nothing to clean")
        return 0

    rows = []
    for task, path in worktrees_under(args.repo, args.worktrees):
        cls, action = classify(args.repo, path, task, args.base, args.include_squashed)
        rows.append((task, cls, action, path))
    for task, path in scout_dirs(args.worktrees):
        action = "keep" if pid_alive(os.path.join(path, "run.json")) else "remove"
        rows.append((task, "scout", action, path))
    sandbox = args.sandbox_home or sandbox_base()
    for task, path in stale_sandbox_homes(args.worktrees, sandbox, os.path.basename(args.repo.rstrip("/"))):
        rows.append((task, "sandbox", "remove", path))
    rows.sort(key=lambda row: row[0])

    print("base: %s %s (as of the last fetch)" % (args.base, short))
    table(rows)
    removable = [row for row in rows if row[2] == "remove"]

    if not args.yes:
        if removable:
            print("%d to remove; run again with --yes to remove them" % len(removable))
        else:
            print("nothing to remove")
        return 0

    if removable and not args.ledger:
        sys.stderr.write("clean: --ledger is required to archive what --yes removes\n")
        return 2

    # Archive first, in full, so a ledger that cannot be written leaves every worktree untouched.
    failed = False
    archived = []
    for task, cls, action, path in removable:
        if cls == "sandbox":
            archived.append((task, cls, action, path))   # a cache, not a task: nothing to archive
            continue
        try:
            if cls == "scout":
                record = history.scout_record(task, path, history.utc_now())
            else:
                record = history.task_record(task, os.path.join(path, ".orchestra"), history.utc_now(), cls,
                                             history.branch_of(path), history.head_of(path))
            history.write_record(args.ledger, record)
        except Exception as exc:   # any failure to archive means the entry must stay
            print("could not archive %s: %s" % (task, exc))
            failed = True
            continue
        archived.append((task, cls, action, path))

    for task, cls, action, path in archived:
        if cls in ("scout", "sandbox"):
            continue   # worktrees first, so git's own checks see the repository as it was
        result = git(args.repo, "worktree", "remove", path)
        if result.returncode == 0:
            print("removed %s" % task)
            continue
        message = next((line.strip() for line in result.stderr.splitlines() if line.strip()), "")
        if not message:
            message = "git worktree remove exited %d" % result.returncode
        print("could not remove %s: %s" % (task, message))
        failed = True

    for task, cls, action, path in archived:
        if cls == "sandbox":
            try:
                rm_writable(path)
            except OSError as exc:
                print("could not remove sandbox home %s: %s" % (task, exc))
                failed = True
            else:
                print("removed sandbox home %s" % task)
            continue
        if cls != "scout":
            continue
        try:
            shutil.rmtree(path)
        except OSError as exc:
            print("could not remove %s: %s" % (task, exc))
            failed = True
        else:
            print("removed %s" % task)

    git(args.repo, "worktree", "prune")
    if not removable:
        print("nothing to remove")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
