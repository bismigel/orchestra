#!/usr/bin/env python3
"""A fake Forgejo/GitHub forge for tests/board.sh: stdlib only, offline, one provider per process.

It binds 127.0.0.1 on a free port and prints that port on the first stdout line. Labels, milestones and issues are
kept in FAKE_FORGE_STATE (a JSON file) so a restart sees the same board. Every request is appended to FAKE_FORGE_LOG
as one JSON line: {method, path, auth_ok, body}. The token value itself is never written to the log; only whether the
Authorization header matched is recorded.

Env:
  FAKE_FORGE_PROVIDER  forgejo (default) | github: the URL and object shape
  FAKE_FORGE_STATE     JSON state file (in-memory when unset)
  FAKE_FORGE_LOG       request log file (no log when unset)
  FAKE_FORGE_TOKEN     the token the client is expected to send
  FAKE_FORGE_REPO      owner/repo the fake serves (default: owner/repo)
"""
import json
import os
import re
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

PROVIDER = os.environ.get("FAKE_FORGE_PROVIDER", "forgejo")
STATE_PATH = os.environ.get("FAKE_FORGE_STATE", "")
LOG = os.environ.get("FAKE_FORGE_LOG", "")
TOKEN = os.environ.get("FAKE_FORGE_TOKEN", "dummy-forge-token-never-print")
REPO = os.environ.get("FAKE_FORGE_REPO", "owner/repo")


def load_state():
    if STATE_PATH:
        try:
            with open(STATE_PATH, encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict):
                return data
        except (OSError, ValueError):
            pass
    return {"next_label": 1, "next_milestone": 1, "next_issue": 1,
            "labels": [], "milestones": [], "issues": []}


STATE = load_state()


def save_state():
    if not STATE_PATH:
        return
    directory = os.path.dirname(STATE_PATH) or "."
    os.makedirs(directory, exist_ok=True)
    tmp = STATE_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(STATE, f, indent=2)
    os.replace(tmp, STATE_PATH)


def parse_json(raw):
    try:
        data = json.loads(raw.decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return {}
    return data if isinstance(data, dict) else {}


def find_label(label_id=None, name=None):
    for label in STATE["labels"]:
        if label_id is not None and label.get("id") == label_id:
            return label
        if name is not None and label.get("name") == name:
            return label
    return None


def find_milestone(value):
    for milestone in STATE["milestones"]:
        if value in (milestone.get("id"), milestone.get("number")):
            return milestone
    return None


def find_issue(number):
    for issue in STATE["issues"]:
        if issue.get("number") == number:
            return issue
    return None


def label_json(label):
    return {"id": label["id"], "name": label["name"], "color": label["color"]}


def issue_labels(issue):
    result = []
    for name in issue.get("labels", []):
        label = find_label(name=name)
        if label:
            result.append(label_json(label))
    return result


def milestone_json(issue):
    title = issue.get("milestone")
    if not title:
        return None
    for milestone in STATE["milestones"]:
        if milestone.get("title") == title:
            return {"id": milestone["id"], "number": milestone["number"],
                    "title": milestone["title"], "state": "open"}
    return None


def issue_json(issue, origin):
    return {
        "id": issue["number"],
        "number": issue["number"],
        "index": issue["number"],
        "title": issue.get("title", ""),
        "body": issue.get("body", ""),
        "state": issue.get("state", "open"),
        "labels": issue_labels(issue),
        "milestone": milestone_json(issue),
        "html_url": origin + "/issues/" + str(issue["number"]),
        "url": origin + ("/api/v1/repos/" if PROVIDER == "forgejo" else "/repos/")
        + REPO + "/issues/" + str(issue["number"]),
    }


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, fmt, *args):
        pass

    # ---- plumbing -------------------------------------------------------------------------------------------------

    def origin(self):
        return f"http://127.0.0.1:{self.server.server_address[1]}"

    def read_body(self):
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = 0
        return self.rfile.read(length) if length > 0 else b""

    def expected_auth(self):
        prefix = "token " if PROVIDER == "forgejo" else "Bearer "
        return prefix + TOKEN

    def log_request_json(self, raw):
        ctype = self.headers.get("Content-Type") or ""
        body = parse_json(raw) if "json" in ctype.lower() else ({"len": len(raw)} if raw else {})
        entry = {
            "method": self.command,
            "path": urllib.parse.urlsplit(self.path).path,
            "auth_ok": self.headers.get("Authorization") == self.expected_auth(),
            "body": body,
        }
        if LOG:
            with open(LOG, "a", encoding="utf-8") as f:
                f.write(json.dumps(entry, ensure_ascii=False) + "\n")

    def send_json(self, status, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def page(self, rows, query):
        key = "per_page" if PROVIDER == "github" else "limit"
        try:
            size = int((query.get(key) or query.get("per_page") or query.get("limit") or ["50"])[0])
            page = int((query.get("page") or ["1"])[0])
        except (TypeError, ValueError):
            size, page = 50, 1
        size = max(1, size)
        page = max(1, page)
        start = (page - 1) * size
        return rows[start:start + size]

    # ---- labels, milestones, issues -------------------------------------------------------------------------------

    def labels(self, method, raw):
        if method == "POST":
            request = parse_json(raw)
            name = str(request.get("name") or "").strip()
            if not name:
                self.send_json(422, {"message": "name is required"})
                return
            label = find_label(name=name)
            if label is None:
                label = {"id": STATE["next_label"], "name": name,
                         "color": str(request.get("color") or "").lstrip("#")}
                STATE["next_label"] += 1
                STATE["labels"].append(label)
                save_state()
            self.send_json(201, label_json(label))
            return
        self.send_json(200, [label_json(label) for label in self.page(STATE["labels"], self.query)])

    def milestones(self, method, raw):
        if method == "POST":
            request = parse_json(raw)
            title = str(request.get("title") or "").strip()
            if not title:
                self.send_json(422, {"message": "title is required"})
                return
            milestone = next((m for m in STATE["milestones"] if m.get("title") == title), None)
            if milestone is None:
                number = STATE["next_milestone"]
                milestone = {"id": number, "number": number, "title": title}
                STATE["next_milestone"] += 1
                STATE["milestones"].append(milestone)
                save_state()
            self.send_json(201, {"id": milestone["id"], "number": milestone["number"],
                                 "title": milestone["title"], "state": "open"})
            return
        rows = [{"id": m["id"], "number": m["number"], "title": m["title"], "state": "open"}
                for m in STATE["milestones"]]
        self.send_json(200, self.page(rows, self.query))

    def pr_issue(self):
        origin = self.origin()
        return {
            "number": 999,
            "title": "PR: should be dropped",
            "body": "",
            "state": "open",
            "labels": [{"name": "orchestra"}],
            "milestone": None,
            "html_url": origin + "/pull/999",
            "pull_request": {},
        }

    def issues(self, method, raw):
        if method == "POST":
            request = parse_json(raw)
            number = STATE["next_issue"]
            STATE["next_issue"] += 1
            names = []
            for value in request.get("labels") or []:
                label = find_label(label_id=value) if PROVIDER == "forgejo" else find_label(name=value)
                if label:
                    names.append(label["name"])
            milestone = None
            if request.get("milestone") is not None:
                found = find_milestone(request.get("milestone"))
                if found:
                    milestone = found["title"]
            issue = {
                "number": number,
                "title": str(request.get("title") or ""),
                "body": str(request.get("body") or ""),
                "state": str(request.get("state") or "open"),
                "labels": names,
                "milestone": milestone,
            }
            STATE["issues"].append(issue)
            save_state()
            self.send_json(201, issue_json(issue, self.origin()))
            return

        wanted = (self.query.get("labels") or [""])[0]
        wanted_names = [name for name in wanted.split(",") if name]
        state = (self.query.get("state") or ["all"])[0]
        rows = []
        for issue in STATE["issues"]:
            if wanted_names and not all(name in issue.get("labels", []) for name in wanted_names):
                continue
            if state != "all" and issue.get("state") != state:
                continue
            rows.append(issue_json(issue, self.origin()))
        page = self.page(rows, self.query)
        if PROVIDER == "github" and (self.query.get("page") or ["1"])[0] == "1":
            page.append(self.pr_issue())
        self.send_json(200, page)

    def update_issue(self, number, raw):
        issue = find_issue(number)
        if issue is None:
            self.send_json(404, {"message": "issue not found"})
            return
        request = parse_json(raw)
        if "title" in request:
            issue["title"] = str(request.get("title") or "")
        if "body" in request:
            issue["body"] = str(request.get("body") or "")
        if "state" in request:
            issue["state"] = str(request.get("state") or "open")
        if "milestone" in request:
            found = find_milestone(request.get("milestone"))
            issue["milestone"] = found["title"] if found else None
        save_state()
        self.send_json(200, issue_json(issue, self.origin()))

    def replace_labels(self, number, raw):
        issue = find_issue(number)
        if issue is None:
            self.send_json(404, {"message": "issue not found"})
            return
        request = parse_json(raw)
        names = []
        for value in request.get("labels") or []:
            label = find_label(label_id=value) if PROVIDER == "forgejo" else find_label(name=value)
            if label:
                names.append(label["name"])
        issue["labels"] = names
        save_state()
        self.send_json(200, issue_labels(issue))

    # ---- dispatch -------------------------------------------------------------------------------------------------

    def dispatch(self):
        raw = self.read_body()
        self.log_request_json(raw)
        if self.headers.get("Authorization") != self.expected_auth():
            self.send_json(401, {"message": "unauthorized"})
            return
        parts = urllib.parse.urlsplit(self.path)
        path = parts.path
        self.query = urllib.parse.parse_qs(parts.query)
        prefix = f"/api/v1/repos/{REPO}" if PROVIDER == "forgejo" else f"/repos/{REPO}"
        if path == prefix and self.command == "GET":
            self.send_json(200, {"id": 1, "full_name": REPO, "name": REPO.split("/")[-1]})
            return
        if not path.startswith(prefix + "/"):
            self.send_json(404, {"message": "not found"})
            return
        suffix = path[len(prefix):]
        match = re.match(r"^/issues/([0-9]+)$", suffix)
        labels_match = re.match(r"^/issues/([0-9]+)/labels$", suffix)
        if suffix == "/labels" and self.command in ("GET", "POST"):
            self.labels(self.command, raw)
        elif suffix == "/milestones" and self.command in ("GET", "POST"):
            self.milestones(self.command, raw)
        elif suffix == "/issues" and self.command in ("GET", "POST"):
            self.issues(self.command, raw)
        elif match and self.command == "PATCH":
            self.update_issue(int(match.group(1)), raw)
        elif labels_match and self.command == "PUT":
            self.replace_labels(int(labels_match.group(1)), raw)
        else:
            self.send_json(404, {"message": "not found"})

    do_GET = dispatch
    do_POST = dispatch
    do_PATCH = dispatch
    do_PUT = dispatch


def main():
    server = HTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())