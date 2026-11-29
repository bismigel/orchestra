"""orchestra board: mirror the local task board to the repository's forge.

`sync` is the only command that writes to the forge. It mirrors one task file to one issue (compact body, status and
delegation labels, an optional wave milestone, closed when the task is done), records the issue number and a content
hash in the committed `docs/work/board.json`, and skips every API write for an unchanged task. `status` is read-only:
one issue list call when the forge is reachable, the local markdown board otherwise. `context` is a thin wrapper over
T8's `lib/context.py`.

Local markdown is the source of truth; the forge is a one-way mirror. The forge token is read from a command, never
printed, never passed on a command line and never stored. Requests only go to the configured API origin, and a redirect
is never followed with the token attached.
"""
import argparse
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import artifact  # noqa: E402  (same directory; imported, never edited)
import task_lint  # noqa: E402  (same directory; imported, never edited)

USER_AGENT = "orchestra-board"
TIMEOUT = 30
LABELS = {
    "orchestra": "0e8a16",
    "status:draft": "fbca04",
    "status:ready": "0e8a16",
    "status:done": "6f42c1",
    "delegation:worker": "1d76db",
    "delegation:split": "d93f0b",
    "delegation:orchestrator": "5319e7",
}
NO_TOKEN = "no forge token: set ORCHESTRA_FORGE_TOKEN_CMD (a command that prints it)"
NO_REMOTE = ("no forge remote found (set ORCHESTRA_BOARD_REPO and ORCHESTRA_FORGE_URL, "
             "or ORCHESTRA_BOARD=off)")


class BoardError(Exception):
    """A usage, config or forge failure: the CLI prints it to stderr and exits 2."""


def env(name, default=""):
    return (os.environ.get(name) or default).strip()


def short(text, limit=120):
    value = " ".join(str("" if text is None else text).split())
    return value if len(value) <= limit else value[:limit - 1] + "\u2026"


def redact(text, token):
    if token:
        return str(text).replace(token, "***")
    return str(text)


# ---- URLs and the HTTP client --------------------------------------------------------------------------------------

class NoRedirect(urllib.request.HTTPRedirectHandler):
    """Never follow a redirect with the forge token attached."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def origin_key(value):
    """(scheme, host, port) of an absolute http(s) URL, or None when it is not one."""
    try:
        parts = urllib.parse.urlsplit(value or "")
        port = parts.port
    except ValueError:
        return None
    scheme = parts.scheme.lower()
    if scheme not in ("http", "https") or not parts.hostname:
        return None
    return scheme, parts.hostname.lower(), port


def normalised_origin(origin):
    """scheme://host[:port], with any path, query, fragment and trailing slash dropped; '' when not http(s)."""
    try:
        parts = urllib.parse.urlsplit(origin or "")
        port = parts.port
    except ValueError:
        return ""
    scheme = parts.scheme.lower()
    if scheme not in ("http", "https") or not parts.hostname:
        return ""
    host = parts.hostname.lower()
    netloc = f"[{host}]" if ":" in host else host
    if port is not None:
        netloc = f"{netloc}:{port}"
    return f"{scheme}://{netloc}"


OPENER = urllib.request.build_opener(NoRedirect)


def request(method, url, token, payload=None, provider="forgejo", api_base=""):
    """One request to the forge. Returns (status, parsed JSON or {}, reason); reason is redacted."""
    if origin_key(url) != origin_key(api_base):
        return 0, {}, "refusing to request outside the configured forge origin"
    if provider == "github":
        headers = {"User-Agent": USER_AGENT, "Authorization": f"Bearer {token}",
                   "Accept": "application/vnd.github+json"}
    else:
        headers = {"User-Agent": USER_AGENT, "Authorization": f"token {token}"}
    data = None
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    try:
        req = urllib.request.Request(url, data=data, method=method, headers=headers)
        with OPENER.open(req, timeout=TIMEOUT) as response:
            status = int(getattr(response, "status", None) or response.getcode() or 0)
            raw = response.read()
    except urllib.error.HTTPError as e:
        # A redirect is not followed (NoRedirect): its 3xx surfaces here.
        status = int(e.code)
        try:
            raw = e.read()
        except OSError:
            raw = b""
        reason = redact(short(getattr(e, "reason", e), 120), token)
    except (urllib.error.URLError, OSError, ValueError) as e:
        return 0, {}, redact(short(getattr(e, "reason", e), 120), token)
    parsed = {}
    if raw:
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            parsed = {}
    return status, parsed, reason if status >= 300 else ""


def items(data):
    return data if isinstance(data, list) else []


def issue_number(issue):
    for key in ("number", "index", "id"):
        try:
            value = int(issue.get(key))
            return value
        except (TypeError, ValueError, AttributeError):
            continue
    return 0


def label_name(label):
    if isinstance(label, dict):
        return str(label.get("name") or "")
    return str(label or "")


def issue_label_names(issue, field="labels"):
    return [name for name in (label_name(label) for label in issue.get(field) or []) if name]


# ---- repository, provider and token -------------------------------------------------------------------------------

def git(repo, *args):
    try:
        return subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True, check=False)
    except OSError:
        return None


def parse_remote(url):
    """(host, path, scheme, port) for an ssh scp-like, ssh:// or http(s) remote URL."""
    value = (url or "").strip()
    if not value:
        return "", "", "", None
    if value.startswith("git@") and ":" in value:
        host_part, path = value[4:].split(":", 1)
        return host_part, path, "https", None
    if "://" in value:
        try:
            parts = urllib.parse.urlsplit(value)
            port = parts.port
        except ValueError:
            return "", "", "", None
        scheme = parts.scheme.lower()
        return parts.hostname or "", parts.path, scheme, port
    return "", value, "", None


def remote_slug(path):
    clean = re.sub(r"\.git$", "", (path or "").strip().strip("/"))
    parts = [part for part in clean.split("/") if part]
    if len(parts) < 2:
        return ""
    return "/".join(parts[-2:])


def detect(repo):
    """Resolve provider, API base and owner/repo, or raise BoardError."""
    base_ref = env("ORCHESTRA_BASE", "origin/main")
    remote = "origin"
    if "/" in base_ref:
        candidate = base_ref.split("/", 1)[0]
        listing = git(repo, "remote")
        remotes = listing.stdout.splitlines() if listing and listing.returncode == 0 else []
        if candidate in remotes:
            remote = candidate
    got = git(repo, "remote", "get-url", remote)
    url = got.stdout.strip() if got and got.returncode == 0 else ""
    host, path, scheme, port = parse_remote(url)

    override = env("ORCHESTRA_BOARD_REPO").strip("/")
    slug = override or remote_slug(path)

    board = env("ORCHESTRA_BOARD", "auto") or "auto"
    if board in ("forgejo", "github"):
        provider = board
    elif host.lower() == "github.com" or host.lower().endswith(".github.com"):
        provider = "github"
    else:
        provider = "forgejo"

    forge_override = env("ORCHESTRA_FORGE_URL")
    if forge_override:
        api_base = normalised_origin(forge_override)
        if not api_base:
            raise BoardError("ORCHESTRA_FORGE_URL is not an http(s) origin")
    elif provider == "github" and not url:
        api_base = ""
    elif provider == "github":
        api_base = "https://api.github.com"
    elif host:
        if scheme in ("http", "https"):
            api_base = normalised_origin(url)
        else:
            host_part = f"[{host}]" if ":" in host else host
            api_base = f"https://{host_part}" + (f":{port}" if port else "")
    else:
        api_base = ""

    if not slug or not api_base:
        raise BoardError(NO_REMOTE)
    return {"repo": repo, "provider": provider, "api_base": api_base, "slug": slug,
            "remote": remote, "url": url}


def token_for(provider):
    command = env("ORCHESTRA_FORGE_TOKEN_CMD")
    if not command and provider == "github":
        command = "gh auth token"
    if not command:
        raise BoardError(NO_TOKEN)
    try:
        result = subprocess.run(command, shell=True, capture_output=True, text=True, timeout=15)
    except (OSError, subprocess.SubprocessError):
        raise BoardError(NO_TOKEN)
    token = result.stdout.strip() if result.returncode == 0 else ""
    if not token:
        raise BoardError(NO_TOKEN)
    return token


# ---- forge endpoints -----------------------------------------------------------------------------------------------

class Forge:
    def __init__(self, config, token):
        self.provider = config["provider"]
        self.base = config["api_base"]
        self.slug = config["slug"]
        self.token = token

    def prefix(self):
        if self.provider == "github":
            return f"/repos/{self.slug}"
        return f"/api/v1/repos/{self.slug}"

    def path(self, suffix=""):
        return self.base + self.prefix() + suffix

    def call(self, method, suffix, payload=None):
        status, data, reason = request(method, self.path(suffix), self.token, payload=payload,
                                       provider=self.provider, api_base=self.base)
        return status, data, redact(reason, self.token)

    def probe(self):
        status, data, _reason = self.call("GET", "")
        if status in (401, 403):
            raise BoardError(f"forge token rejected (HTTP {status}): check ORCHESTRA_FORGE_TOKEN_CMD")
        if status < 200 or status >= 300 or not isinstance(data, dict) \
                or not ("full_name" in data or "id" in data):
            raise BoardError(f"forge API not reachable at {self.base} "
                             "(set ORCHESTRA_FORGE_URL to the API base, e.g. a port-forward)")

    def label_map(self):
        """name -> reference (numeric id for forgejo, name for github)."""
        found = {}
        page = 1
        size = 100 if self.provider == "github" else 50
        while True:
            sep = "?" if "?" not in self.prefix() else "&"
            query = f"per_page={size}&page={page}" if self.provider == "github" \
                else f"limit={size}&page={page}"
            status, data, reason = self.call("GET", f"/labels{sep}{query}")
            if status != 200:
                raise BoardError(f"forge API error listing labels (HTTP {status})" +
                                 (f": {reason}" if reason else ""))
            batch = items(data)
            for label in batch:
                if not isinstance(label, dict):
                    continue
                name = label.get("name")
                if not name:
                    continue
                found[str(name)] = label.get("id") if self.provider == "forgejo" else str(name)
            if len(batch) < size:
                break
            page += 1
        return found

    def ensure_labels(self):
        found = self.label_map()
        for name, color in LABELS.items():
            if name in found:
                continue
            body = {"name": name, "color": color if self.provider == "github" else "#" + color}
            status, data, reason = self.call("POST", "/labels", body)
            if status not in (200, 201):
                raise BoardError(f"forge API error creating label {name} (HTTP {status})" +
                                 (f": {reason}" if reason else ""))
            if self.provider == "forgejo":
                found[name] = data.get("id") if isinstance(data, dict) else None
            else:
                found[name] = name
        return found

    def milestone_map(self):
        """title -> reference (numeric id for forgejo, number for github)."""
        found = {}
        page = 1
        size = 100 if self.provider == "github" else 50
        while True:
            query = f"state=open&per_page={size}&page={page}" if self.provider == "github" \
                else f"state=open&limit={size}&page={page}"
            status, data, reason = self.call("GET", f"/milestones?{query}")
            if status != 200:
                raise BoardError(f"forge API error listing milestones (HTTP {status})" +
                                 (f": {reason}" if reason else ""))
            batch = items(data)
            for milestone in batch:
                if not isinstance(milestone, dict) or not milestone.get("title"):
                    continue
                key = "number" if self.provider == "github" else "id"
                found[str(milestone["title"])] = milestone.get(key)
            if len(batch) < size:
                break
            page += 1
        return found

    def ensure_milestone(self, wave):
        if not wave:
            return None
        title = f"wave-{wave}"
        found = self.milestone_map()
        if title in found:
            return found[title]
        status, data, reason = self.call("POST", "/milestones", {"title": title})
        if status not in (200, 201):
            raise BoardError(f"forge API error creating milestone {title} (HTTP {status})" +
                             (f": {reason}" if reason else ""))
        key = "number" if self.provider == "github" else "id"
        return data.get(key) if isinstance(data, dict) else None

    def list_issues(self):
        found = []
        page = 1
        size = 100 if self.provider == "github" else 50
        while True:
            if self.provider == "github":
                query = f"labels=orchestra&state=all&per_page={size}&page={page}"
            else:
                query = f"labels=orchestra&state=all&type=issues&limit={size}&page={page}"
            status, data, reason = self.call("GET", f"/issues?{query}")
            if status != 200:
                raise BoardError(f"forge API error listing issues (HTTP {status})" +
                                 (f": {reason}" if reason else ""))
            batch = items(data)
            for issue in batch:
                if not isinstance(issue, dict):
                    continue
                if self.provider == "github" and "pull_request" in issue:
                    continue
                found.append(issue)
            if len(batch) < size:
                break
            page += 1
        return found


# ---- task files and the compact issue body ------------------------------------------------------------------------

def tasks_dir(repo):
    return env("ORCHESTRA_TASKS_DIR", "docs/work/tasks")


def board_path(repo):
    configured = tasks_dir(repo)
    parent = os.path.dirname(configured.rstrip("/")) or "."
    return os.path.join(repo, parent, "board.json")


def load_board(repo):
    path = board_path(repo)
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        data = {}
    if not isinstance(data, dict):
        data = {}
    if not isinstance(data.get("tasks"), dict):
        data["tasks"] = {}
    for key in ("provider", "forge_url", "repo"):
        data.setdefault(key, "")
    return data


def write_board(repo, board):
    path = board_path(repo)
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".orchestra-board.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(json.dumps(board, indent=2, ensure_ascii=False) + "\n")
        os.replace(tmp, path)
    finally:
        try:
            os.remove(tmp)
        except OSError:
            pass


def one_line(text):
    return " ".join(str(text or "").split())


def first_paragraph(section):
    lines = []
    for line in (section or "").splitlines():
        if not line.strip():
            if lines:
                break
            continue
        lines.append(line.strip())
    return one_line(" ".join(lines))


def proof_commands(section):
    found = []
    for match in re.finditer(r"proof:\s*`([^`]+)`", section or "", re.I):
        command = one_line(match.group(1))
        if command and command not in found:
            found.append(command)
        if len(found) == 3:
            break
    return found


def owns_paths(section):
    found = []
    for path, _is_new in task_lint.paths_in(section or ""):
        if path and path not in found:
            found.append(path)
        if len(found) == 6:
            break
    return found


def issue_body(task, context):
    parts = [task["id"], task["delegation"]]
    if task["wave"]:
        parts.append(f"wave {task['wave']}")
    goal = task["goal"] or task["title"]
    goal = short(goal, 300)
    proofs = ", ".join(f"`{command}`" for command in task["proofs"]) or "(none)"
    owns = ", ".join(f"`{path}`" for path in task["owns"]) or "(none)"
    body = "\n".join([
        "**" + " \u00b7 ".join(parts) + f"** \u2014 status: {task['status']}",
        "",
        goal,
        "",
        f"Acceptance: {proofs}",
        f"Owns: {owns}",
        f"Spec: `{task['spec']}`",
        f"Context: {context or '(not published)'}",
        "",
        f"Synced by orchestra from {task['repo_slug']}. Edit the task file, not this issue; re-run board sync.",
    ])
    if len(body) > 1200:
        cut = body.rfind("\n", 0, 1200)
        body = body[:cut if cut > 0 else 1200].rstrip()
    return body


def make_task(repo, config, path, forced_id=""):
    try:
        front, sections = task_lint.parse(path)
    except (OSError, ValueError, IndexError):
        return None
    task_id = (front.get("id") or forced_id).strip()
    if not task_id:
        return None
    filename = os.path.basename(path)
    status = (front.get("status") or "draft").strip()
    delegation = (front.get("delegation") or "").strip()
    wave = (front.get("wave") or "").strip()
    title = (front.get("title") or task_id).strip()
    spec = os.path.join(tasks_dir(repo), filename)
    task = {
        "id": task_id,
        "file": path,
        "filename": filename,
        "spec": spec,
        "title": title,
        "status": status,
        "delegation": delegation,
        "wave": wave,
        "goal": first_paragraph(sections.get("goal", "")),
        "proofs": proof_commands(sections.get("acceptance", "")),
        "owns": owns_paths(sections.get("owns", "")),
        "repo_slug": config["slug"] if config else "",
        "artifact": (front.get("artifact") or "").strip(),
        "spec_text": artifact.load_text(path),
    }
    return task


def selected_tasks(repo, config, ids):
    """[(task, warning)] in sync order. Raises BoardError for an explicit id with no file."""
    directory = os.path.join(repo, tasks_dir(repo))
    if ids:
        found = []
        for task_id in ids:
            matches = sorted(glob.glob(os.path.join(directory, task_id + "-*.md")))
            if not matches:
                raise BoardError(f"no task file for {task_id}")
            task = make_task(repo, config, matches[0], forced_id=task_id)
            if task is None:
                raise BoardError(f"no task file for {task_id}")
            found.append((task, ""))
        return found
    found = []
    for path in sorted(glob.glob(os.path.join(directory, "*.md"))):
        task = make_task(repo, config, path)
        if task is None:
            found.append((None, f"skipping {os.path.basename(path)}: no id in front matter"))
            continue
        found.append((task, ""))
    return found


def plan_task(task, board):
    """Set the rendered body and hash on the task using board.json's artifact URL."""
    entry = board["tasks"].get(task["id"], {})
    if not isinstance(entry, dict):
        entry = {}
    plan_with_entry(task, entry)


def plan_with_entry(task, entry, context=None):
    """Set the rendered body and hash on the task from one board entry, with an optional Context line."""
    artifact_url = str(entry.get("artifact_url") or "")
    if context is None:
        context = artifact_url or "(not published)"
    task["body"] = issue_body(task, context)
    material = "\n".join([task["title"], task["status"], task["delegation"], task["wave"], task["body"]])
    if entry.get("context_hash"):
        material += "\n" + str(entry["context_hash"])
    task["hash"] = hashlib.sha256(material.encode("utf-8")).hexdigest()
    task["entry"] = entry
    task["unchanged"] = bool(entry.get("issue")) and entry.get("hash") == task["hash"]


def entry_for(task, existing):
    entry = dict(existing) if isinstance(existing, dict) else {}
    for key in ("artifact_url", "artifact_id", "artifact_version", "context_hash"):
        entry.setdefault(key, "")
    entry["hash"] = task["hash"]
    return entry


# ---- linked context artifact ---------------------------------------------------------------------------------------

def context_artifact_dir(repo_slug):
    """The local context artifact root: <artifacts>/<repo slug with / -> _>/context."""
    base = env("ORCHESTRA_ARTIFACTS_DIR") or os.path.expanduser("~/.local/share/orchestra/artifacts")
    name = (repo_slug or "repo").replace("/", "_")
    return os.path.join(base, name, "context")


WIREFRAME_RE = re.compile(r"docs/plan/wireframes/[A-Za-z0-9._-]+\.html")


def wireframes_for(repo, task):
    """Every existing wireframe the spec references, deduped in order: [(relpath, html_text)]."""
    found = []
    seen = set()
    for relpath in WIREFRAME_RE.findall(task.get("spec_text") or ""):
        if relpath in seen:
            continue
        seen.add(relpath)
        full = os.path.join(repo, relpath)
        if os.path.isfile(full):
            found.append((relpath, artifact.load_text(full)))
    return found


def wants_artifact(repo, task):
    """Whether board sync should publish a context artifact for this task."""
    flag = (task.get("artifact") or "").lower()
    if flag in ("none", "false", "no", "off"):
        return False
    if flag in ("visual", "true", "yes", "on"):
        return True
    return bool(wireframes_for(repo, task))


def render_context_html(task, wireframes):
    """One standalone HTML page with only the visual content: the referenced wireframes.

    The spec and its context bundle already live in the issue body, the spec file and the worker's context.md, so
    they are not duplicated here. No external assets and no issue URL. Wireframes are embedded inert: sandbox=""
    blocks scripts and every byte goes through artifact.esc before it reaches the srcdoc attribute.
    """
    title = f"{task['id']} \u2014 {task['title']}"
    wireframe_blocks = "".join(
        f"<h3><code>{artifact.esc(relpath)}</code></h3>"
        f'<iframe sandbox="" srcdoc="{artifact.esc(html)}" '
        'style="width:100%;height:32rem;border:1px solid var(--line);border-radius:8px;background:#fff"></iframe>'
        for relpath, html in wireframes)
    body = f'<section class="card"><h2>Wireframes</h2>{wireframe_blocks}</section>' if wireframes \
        else '<section class="card"><p class="muted">(no visual content referenced)</p></section>'
    repo = task.get("repo_slug") or ""
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{artifact.esc(title)}</title>
<style>
:root {{ color-scheme: light dark; --bg:#f7f7f5; --fg:#1d1d1b; --card:#fff; --muted:#6b6b66; --line:#ddd; --accent:#2f6f4e; }}
@media (prefers-color-scheme: dark) {{ :root {{ --bg:#171816; --fg:#ecece7; --card:#20221f; --muted:#a6a79f; --line:#3a3d37; --accent:#8fd3a8; }} }}
* {{ box-sizing: border-box; }}
body {{ margin:0; padding:2rem; background:var(--bg); color:var(--fg); font:15px/1.55 system-ui,-apple-system,"Segoe UI",sans-serif; }}
main {{ max-width: 60rem; margin:0 auto; }}
h1 {{ font-size:1.35rem; margin:0 0 .25rem; }}
p.links {{ color:var(--muted); margin:0 0 1.5rem; overflow-wrap:anywhere; }}
.card {{ background:var(--card); border:1px solid var(--line); border-radius:10px; padding:1rem 1.25rem; margin:0 0 1rem; }}
.card h2 {{ font-size:1.05rem; margin:0 0 .6rem; }}
.muted {{ color:var(--muted); }}
code {{ font:.9em ui-monospace,SFMono-Regular,Menlo,monospace; background:rgba(127,127,127,.13); padding:.05rem .25rem; border-radius:3px; overflow-wrap:anywhere; }}
pre {{ overflow:auto; background:var(--bg); border:1px solid var(--line); border-radius:8px; padding:.75rem; font:12.5px/1.45 ui-monospace,SFMono-Regular,Menlo,monospace; }}
blockquote {{ margin:.5rem 0; padding:.2rem .8rem; border-left:3px solid var(--line); color:var(--muted); }}
ul, ol {{ margin:.25rem 0; padding-left:1.3rem; }}
</style>
</head>
<body>
<main>
<h1>{artifact.esc(title)}</h1>
<p class="links">Repository: <code>{artifact.esc(repo)}</code> \u00b7 Spec: <code>{artifact.esc(task['spec'])}</code></p>
{body}
</main>
</body>
</html>
"""


def context_line(artifact_url, local_path="", failed=False):
    if artifact_url:
        return artifact_url
    if failed and local_path:
        return f"(not published; local copy: {local_path})"
    return "(not published)"


def prepare_context(repo, task, entry):
    """Render and save the local context page, then publish when configured and changed.

    Returns (entry, context line). The local copy is written before any network call and is kept on failure. The
    artifact is published before the issue write, so the issue body can carry the stable link.
    """
    merged = dict(entry) if isinstance(entry, dict) else {}
    for key in ("artifact_url", "artifact_id", "artifact_version", "context_hash"):
        merged.setdefault(key, "")

    wireframes = wireframes_for(repo, task)
    html_text = render_context_html(task, wireframes)
    local_path = os.path.join(context_artifact_dir(task.get("repo_slug")), task["id"], "index.html")
    artifact.write_text(local_path, html_text)
    # Only the visual bytes version the artifact: a spec-text edit must not republish it.
    context_hash = hashlib.sha256(
        "\n".join(html for _rel, html in wireframes).encode("utf-8")
    ).hexdigest()

    origin = artifact.remote_origin()
    token = artifact.remote_token() if origin else ""
    if not origin:
        merged["context_hash"] = context_hash
        return merged, context_line("")
    if not token:
        print(f"orchestra-board: context artifact not published for {task['id']} (no artifact token); "
              f"local copy: {local_path}", file=sys.stderr)
        merged["context_hash"] = context_hash
        merged["artifact_url"] = ""
        return merged, context_line("", local_path, failed=True)
    if merged.get("context_hash") == context_hash and merged.get("artifact_url"):
        return merged, context_line(str(merged["artifact_url"]))

    existing = None
    if merged.get("artifact_id") and merged.get("artifact_version"):
        existing = {"artifact_id": merged["artifact_id"],
                    "artifact_version": merged["artifact_version"]}
    url, reason, artifact_id, version_id = artifact.publish_context_remote(
        origin, token, local_path, f"{task['id']} context", existing)
    merged["context_hash"] = context_hash
    if url:
        merged["artifact_url"] = url
        merged["artifact_id"] = artifact_id
        merged["artifact_version"] = version_id
        return merged, context_line(url)
    merged["artifact_url"] = ""
    print(f"orchestra-board: context artifact publish failed for {task['id']} ({reason}); "
          f"local copy: {local_path}", file=sys.stderr)
    return merged, context_line("", local_path, failed=True)


# ---- sync ----------------------------------------------------------------------------------------------------------

def label_refs(label_map, names):
    return [label_map[name] for name in names if name in label_map]


def sync_task(forge, task, labels, milestone):
    status, data, reason = forge.call("POST", "/issues", {
        "title": f"{task['id']}: {task['title']}",
        "body": task["body"],
        "labels": label_refs(labels, ["orchestra", f"status:{task['status']}",
                                      f"delegation:{task['delegation']}"]),
        **({"milestone": milestone} if milestone is not None else {}),
    })
    if status not in (200, 201):
        raise BoardError(f"forge API error creating issue {task['id']} (HTTP {status})" +
                         (f": {reason}" if reason else ""))
    number = issue_number(data if isinstance(data, dict) else {})
    if not number:
        raise BoardError(f"forge did not return an issue number for {task['id']}")
    return number, str(data.get("html_url") or data.get("url") or "")


def update_task(forge, task, number, labels, milestone):
    payload = {
        "title": f"{task['id']}: {task['title']}",
        "body": task["body"],
        "state": "closed" if task["status"] == "done" else "open",
    }
    if milestone is not None:
        payload["milestone"] = milestone
    status, data, reason = forge.call("PATCH", f"/issues/{number}", payload)
    if status not in (200, 201):
        raise BoardError(f"forge API error updating issue #{number} (HTTP {status})" +
                         (f": {reason}" if reason else ""))
    issue_url = ""
    if isinstance(data, dict):
        issue_url = str(data.get("html_url") or data.get("url") or "")
    status, _data, reason = forge.call("PUT", f"/issues/{number}/labels", {
        "labels": label_refs(labels, ["orchestra", f"status:{task['status']}",
                                      f"delegation:{task['delegation']}"]),
    })
    if status not in (200, 201):
        raise BoardError(f"forge API error replacing labels on #{number} (HTTP {status})" +
                         (f": {reason}" if reason else ""))
    return issue_url


def cmd_sync(repo, ids, dry_run=False, no_artifact=False):
    if env("ORCHESTRA_BOARD", "auto") == "off":
        raise BoardError("ORCHESTRA_BOARD=off: the forge board is disabled")

    board = load_board(repo)
    if dry_run:
        # detect() only reads git configuration: no token, no network. It supplies the same repo slug the real sync
        # hashes into the body, so an unchanged task really plans as unchanged.
        try:
            config = detect(repo)
        except BoardError:
            config = None
        for task, warning in selected_tasks(repo, config, ids):
            if warning:
                print(f"orchestra-board: {warning}", file=sys.stderr)
                continue
            plan_task(task, board)
            action = "unchanged" if task["unchanged"] else ("update" if task["entry"].get("issue") else "create")
            if not no_artifact and wants_artifact(repo, task):
                action += " +artifact"
            print(f"{task['id']}: {action}")
        return 0

    config = detect(repo)
    token = token_for(config["provider"])
    forge = Forge(config, token)
    forge.probe()

    tasks = selected_tasks(repo, config, ids)
    for _task, warning in tasks:
        if warning:
            print(f"orchestra-board: {warning}", file=sys.stderr)

    labels = forge.ensure_labels()
    dirty = False
    if board.get("provider") != config["provider"] or board.get("forge_url") != config["api_base"] \
            or board.get("repo") != config["slug"]:
        board["provider"] = config["provider"]
        board["forge_url"] = config["api_base"]
        board["repo"] = config["slug"]
        dirty = True

    for task, warning in tasks:
        if warning:
            continue
        task_entry = board["tasks"].get(task["id"], {})
        task_entry = dict(task_entry) if isinstance(task_entry, dict) else {}
        if no_artifact or not wants_artifact(repo, task):
            # No artifact wanted (--no-artifact or a text-only task): no render, no local write, no publish, and
            # clear any artifact fields a previous sync left behind so the issue body stays truthful.
            for key in ("artifact_url", "artifact_id", "artifact_version", "context_hash"):
                task_entry[key] = ""
            context_value = context_line("")
        else:
            # Publish the artifact before the issue write: the body needs its stable link.
            task_entry, context_value = prepare_context(repo, task, task_entry)
        plan_with_entry(task, task_entry, context_value)
        if task["unchanged"]:
            print(f"{task['id']}: issue #{task['entry']['issue']} unchanged ({task['status']})")
            continue
        milestone = forge.ensure_milestone(task["wave"])
        existing = task["entry"]
        if existing.get("issue"):
            number = int(existing["issue"])
            issue_url = update_task(forge, task, number, labels, milestone)
            action = "updated"
        else:
            number, issue_url = sync_task(forge, task, labels, milestone)
            action = "created"
        entry = entry_for(task, existing)
        entry["issue"] = number
        entry["issue_url"] = issue_url or str(existing.get("issue_url") or "")
        board["tasks"][task["id"]] = entry
        dirty = True
        print(f"{task['id']}: issue #{number} {action} ({task['status']})")

    if dirty:
        write_board(repo, board)
    return 0


# ---- status --------------------------------------------------------------------------------------------------------

def local_rows(repo, board):
    rows = []
    directory = os.path.join(repo, tasks_dir(repo))
    for path in sorted(glob.glob(os.path.join(directory, "*.md"))):
        try:
            front, _sections = task_lint.parse(path)
        except (OSError, ValueError, IndexError):
            continue
        task_id = (front.get("id") or "").strip()
        if not task_id:
            continue
        entry = board["tasks"].get(task_id, {})
        entry = entry if isinstance(entry, dict) else {}
        rows.append({
            "id": task_id,
            "title": (front.get("title") or task_id).strip(),
            "status": (front.get("status") or "").strip(),
            "delegation": (front.get("delegation") or "").strip(),
            "wave": (front.get("wave") or "").strip(),
            "issue": entry.get("issue") or None,
            "issue_url": str(entry.get("issue_url") or ""),
            "artifact_url": str(entry.get("artifact_url") or ""),
        })
    return rows


def milestone_wave(issue):
    milestone = issue.get("milestone") if isinstance(issue, dict) else None
    title = ""
    if isinstance(milestone, dict):
        title = str(milestone.get("title") or "")
    elif isinstance(milestone, str):
        title = milestone
    match = re.match(r"^wave-(.+)$", title)
    return match.group(1) if match else ""


def forge_rows(repo, board, forge):
    local = {row["id"]: row for row in local_rows(repo, board)}
    rows = []
    for issue in forge.list_issues():
        title = str(issue.get("title") or "")
        if not title.strip():
            continue
        if ":" in title:
            task_id, rest = title.split(":", 1)
        else:
            task_id, rest = title, ""
        task_id = task_id.strip()
        if not task_id:
            continue
        names = issue_label_names(issue)
        status = next((name[len("status:"):] for name in names if name.startswith("status:")), "")
        delegation = next((name[len("delegation:"):] for name in names
                           if name.startswith("delegation:")), "")
        known = local.get(task_id, {})
        entry = board["tasks"].get(task_id, {})
        entry = entry if isinstance(entry, dict) else {}
        rows.append({
            "id": task_id,
            "title": known.get("title") or rest.strip() or task_id,
            "status": status or known.get("status", ""),
            "delegation": delegation or known.get("delegation", ""),
            "wave": known.get("wave") or milestone_wave(issue),
            "issue": issue_number(issue) or None,
            "issue_url": str(issue.get("html_url") or issue.get("url") or ""),
            "artifact_url": str(entry.get("artifact_url") or ""),
        })
    rows.sort(key=lambda row: row["id"])
    return rows


def print_table(rows):
    headers = ["ID", "STATUS", "DELEGATION", "WAVE", "ISSUE", "TITLE"]
    values = [[str(row.get(key.lower()) or "") for key in headers[:-1]]
              + [short(row.get("title", ""), 60)] for row in rows]
    widths = [len(header) for header in headers]
    for row in values:
        for index, value in enumerate(row[:-1]):
            widths[index] = max(widths[index], len(value))
    print("  ".join(headers[index] if index == len(headers) - 1 else headers[index].ljust(widths[index])
                    for index in range(len(headers))))
    for row in values:
        print("  ".join(row[index] if index == len(row) - 1 else row[index].ljust(widths[index])
                        for index in range(len(row))))


def cmd_status(repo, as_json=False, local_only=False):
    board = load_board(repo)
    rows = None
    if not local_only and env("ORCHESTRA_BOARD", "auto") != "off":
        try:
            config = detect(repo)
            token = token_for(config["provider"])
            forge = Forge(config, token)
            forge.probe()
            rows = forge_rows(repo, board, forge)
        except (BoardError, OSError, ValueError) as e:
            print(f"orchestra-board: {e}; using the local board", file=sys.stderr)
    if rows is None:
        rows = local_rows(repo, board)
    if as_json:
        print(json.dumps(rows, indent=2, ensure_ascii=False))
    else:
        print_table(rows)
    return 0


# ---- context -------------------------------------------------------------------------------------------------------

def cmd_context(repo, task, out=""):
    here = env("ORCHESTRA_HERE") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    script = os.path.join(here, "lib", "context.py")
    if not os.path.isfile(script):
        raise BoardError("lib/context.py not installed")
    args = [sys.executable, "-I", script, "--repo", repo, "--task", task]
    if out:
        args += ["--out", out]
    return subprocess.run(args, check=False).returncode


# ---- CLI -----------------------------------------------------------------------------------------------------------

def main(argv):
    parser = argparse.ArgumentParser(prog="orchestra-board")
    parser.add_argument("--repo", required=True, help="repository directory")
    sub = parser.add_subparsers(dest="command", required=True)

    sync = sub.add_parser("sync", help="mirror task files to forge issues")
    sync.add_argument("ids", nargs="*", help="task ids (default: every task file)")
    sync.add_argument("--dry-run", action="store_true", help="print the plan without network or writes")
    sync.add_argument("--no-artifact", action="store_true", help="do not render, save or publish context artifacts")

    status = sub.add_parser("status", help="show the board from the forge, or locally")
    status.add_argument("--json", action="store_true")
    status.add_argument("--local", action="store_true", help="local scan only, no network")

    context = sub.add_parser("context", help="render the local context bundle for a task")
    context.add_argument("id")
    context.add_argument("--out", default="")

    args = parser.parse_args(argv)
    repo = os.path.abspath(args.repo)
    try:
        if args.command == "sync":
            return cmd_sync(repo, args.ids, dry_run=args.dry_run, no_artifact=args.no_artifact)
        if args.command == "status":
            return cmd_status(repo, as_json=args.json, local_only=args.local)
        if args.command == "context":
            return cmd_context(repo, args.id, out=args.out)
    except BoardError as e:
        print(f"orchestra-board: {e}", file=sys.stderr)
        return 2
    parser.error("unknown command")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))