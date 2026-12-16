"""Shared helpers for agentops scripts and .claude hooks.

Standard library only. Every path is resolved against the *main checkout*, so a session in a
worktree reads and writes the same tickets, registry and state as the lead.
"""
from __future__ import annotations

import datetime as _dt
import fnmatch
import json
import os
import re
import subprocess
import sys
from pathlib import Path

LIB_DIR = Path(__file__).resolve().parent
CHECKOUT_ROOT = LIB_DIR.parent.parent  # the checkout this copy of agentops lives in


def now() -> str:
    """ISO 8601 with the local timezone offset, e.g. 2026-12-08T14:32:05+05:30."""
    return _dt.datetime.now().astimezone().replace(microsecond=0).isoformat()


def parse_time(value: str) -> _dt.datetime | None:
    try:
        return _dt.datetime.fromisoformat(value)
    except (TypeError, ValueError):
        return None


def run(args: list[str], cwd: Path | str | None = None, check: bool = False) -> subprocess.CompletedProcess:
    return subprocess.run(args, cwd=cwd, capture_output=True, text=True, check=check)


def git(*args: str, cwd: Path | str | None = None) -> str | None:
    """Run git; return stripped stdout, or None if git fails."""
    proc = run(["git", *args], cwd=cwd or CHECKOUT_ROOT)
    return proc.stdout.strip() if proc.returncode == 0 else None


def toplevel(cwd: Path | str | None = None) -> Path:
    top = git("rev-parse", "--show-toplevel", cwd=cwd)
    return Path(top) if top else CHECKOUT_ROOT


def main_root() -> Path:
    """The main checkout, even when called from inside a worktree.

    AGENTOPS_MAIN (set by agentops/bin/agent) wins; then git's common dir; then this checkout.
    """
    env = os.environ.get("AGENTOPS_MAIN")
    if env:
        return Path(env)
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    if common:
        return Path(common).parent
    return CHECKOUT_ROOT


def agentops_dir() -> Path:
    return main_root() / "agentops"


# --------------------------------------------------------------------------- config

CONFIG_DEFAULTS = {
    "ticket_prefix": "AF",       # tickets are AF-001, AF-002 …
    "main_branch": "main",       # the branch land merges into
    "remote": "origin",          # the git remote land pushes to
    "protected": "",             # space-separated path globs no session may edit (vendored code, fixtures …)
}


def config() -> dict:
    """agentops/config: `key = value` lines, `#` comments. Missing keys take CONFIG_DEFAULTS."""
    out = dict(CONFIG_DEFAULTS)
    path = agentops_dir() / "config"
    if path.exists():
        for line in path.read_text().splitlines():
            line = line.split("#", 1)[0].strip()
            if "=" in line:
                key, _, value = line.partition("=")
                out[key.strip()] = value.strip()
    return out


def ticket_prefix() -> str:
    return config()["ticket_prefix"].upper() or "AF"


def key_pattern() -> str:
    """Regex for a ticket key, e.g. AF-\\d+."""
    return rf"{re.escape(ticket_prefix())}-\d+"


def protected_globs() -> list[str]:
    return config()["protected"].split()


def is_protected(rel_path: str) -> bool:
    return any(fnmatch.fnmatch(rel_path, g) or rel_path.startswith(g.rstrip("*").rstrip("/") + "/")
               for g in protected_globs() if g)


def state_dir() -> Path:
    d = agentops_dir() / "state"
    d.mkdir(parents=True, exist_ok=True)
    return d


# --------------------------------------------------------------------------- identity

def identity() -> dict:
    """Who this session is, from the environment agentops/bin/agent sets at launch.

    A session started by hand (you, or any session not launched through the script) has no
    AGENT_NAME and is treated as human-driven.
    """
    return {
        "name": os.environ.get("AGENT_NAME", ""),
        "role": os.environ.get("AGENT_ROLE", ""),
        "ticket": os.environ.get("AGENT_TICKET", ""),
        "model": os.environ.get("AGENT_MODEL", ""),
        "effort": os.environ.get("AGENT_EFFORT", ""),
        "lead": os.environ.get("AGENT_LEAD", ""),
    }


def is_registered() -> bool:
    return bool(os.environ.get("AGENT_NAME"))


# --------------------------------------------------------------------------- roles and leads

def roles() -> dict:
    """agentops/roles.tsv: role -> {model, effort, worktree, window}."""
    out = {}
    path = main_root() / "agentops" / "roles.tsv"
    if not path.exists():
        return out
    for line in path.read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        parts = line.split()
        out[parts[0]] = {"model": parts[1], "effort": parts[2], "worktree": parts[3] == "yes",
                         "window": parts[4] if len(parts) > 4 else ""}  # unused: one window each
    return out


def infer_role(name: str, known: dict | None = None) -> str:
    """The role a session name implies: `lead`, `lead-web` and `lead2` are leads, `eng-api` an engineer.

    Any number of sessions can share a role: the name is `<role>` or `<role>-<anything>`.
    """
    # Decision: roles are many-per-name by naming convention, not by a per-role list. Rejected:
    # one session per role (a single `lead`), which made two leads on two features impossible.
    known = roles() if known is None else known
    if name in known:
        return name
    if name.startswith("eng-") and "engineer" in known:
        return "engineer"
    for role in sorted(known, key=len, reverse=True):
        if re.fullmatch(rf"{re.escape(role)}(-[\w.-]+|\d+)", name):
            return role
    return ""


def role_of(name: str) -> str:
    """A running or past session's role: its registry row, else what its name implies."""
    row = latest_by_name(name)
    return (row or {}).get("role") or infer_role(name)


def is_lead(name: str) -> bool:
    return bool(name) and role_of(name) == "lead"


def lead_of(name: str, ticket_key: str = "") -> str:
    """Who a session reports to: the lead it was started under, else its ticket's lead, else ``."""
    if name == identity()["name"] and identity()["lead"]:
        return identity()["lead"]
    row = latest_by_name(name) or {}
    if row.get("lead"):
        return row["lead"]
    t = find_ticket(ticket_key or row.get("ticket", "")) if (ticket_key or row.get("ticket")) else None
    return (t or {}).get("lead", "")


def leads() -> list[str]:
    """Every lead session that has ever run, oldest first."""
    seen = []
    for row in read_registry():
        if row.get("role") == "lead" and row.get("name") and row["name"] not in seen:
            seen.append(row["name"])
    return seen


# --------------------------------------------------------------------------- locking

class Lock:
    """A directory lock (mkdir is atomic). Stale after 30 s."""

    def __init__(self, name: str):
        self.path = state_dir() / f".lock-{name}"

    def __enter__(self):
        import time
        deadline = time.time() + 10
        while True:
            try:
                self.path.mkdir()
                return self
            except FileExistsError:
                try:
                    if time.time() - self.path.stat().st_mtime > 30:
                        self.path.rmdir()
                        continue
                except FileNotFoundError:
                    continue
                if time.time() > deadline:
                    raise TimeoutError(f"lock {self.path} held too long")
                time.sleep(0.05)

    def __exit__(self, *exc):
        try:
            self.path.rmdir()
        except FileNotFoundError:
            pass


# --------------------------------------------------------------------------- registry

REGISTRY_FIELDS = [
    "started_at", "ended_at", "name", "role", "session_id", "source", "ticket",
    "model", "effort", "cwd", "branch", "transcript_path", "parent", "lead",
]


def registry_path() -> Path:
    return agentops_dir() / "sessions.tsv"


def read_registry() -> list[dict]:
    path = registry_path()
    if not path.exists():
        return []
    rows = []
    lines = path.read_text().splitlines()
    if not lines:
        return []
    header = lines[0].split("\t")
    for line in lines[1:]:
        if not line.strip():
            continue
        values = line.split("\t")
        rows.append(dict(zip(header, values + [""] * (len(header) - len(values)))))
    return rows


def write_registry(rows: list[dict]) -> None:
    path = registry_path()
    out = ["\t".join(REGISTRY_FIELDS)]
    for row in rows:
        out.append("\t".join(str(row.get(f, "")).replace("\t", " ") for f in REGISTRY_FIELDS))
    path.write_text("\n".join(out) + "\n")


def append_registry(row: dict) -> None:
    with Lock("registry"):
        rows = read_registry()
        rows.append(row)
        write_registry(rows)


def update_registry(session_id: str, **fields) -> None:
    with Lock("registry"):
        rows = read_registry()
        for row in reversed(rows):
            if row.get("session_id") == session_id:
                row.update(fields)
                break
        write_registry(rows)


def latest_by_name(name: str) -> dict | None:
    for row in reversed(read_registry()):
        if row.get("name") == name:
            return row
    return None


# --------------------------------------------------------------------------- live state

def state_file(session_id: str) -> Path:
    return state_dir() / f"{session_id}.json"


def read_state(session_id: str) -> dict:
    try:
        return json.loads(state_file(session_id).read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return {}


def write_state(sid: str, **fields) -> dict:
    data = read_state(sid)
    data.update(fields)
    data["updated_at"] = now()
    tmp = state_file(sid).with_suffix(f".{os.getpid()}.tmp")  # two hooks may write at once
    tmp.write_text(json.dumps(data, indent=1))
    tmp.replace(state_file(sid))
    return data


def all_states() -> list[dict]:
    out = []
    for f in sorted(state_dir().glob("*.json")):
        try:
            out.append(json.loads(f.read_text()))
        except json.JSONDecodeError:
            continue
    return out


def pid_alive(pid) -> bool:
    try:
        os.kill(int(pid), 0)
        return True
    except (ProcessLookupError, ValueError, TypeError):
        return False
    except PermissionError:
        return True


def find_claude_pid() -> int | None:
    """Walk up from this process to the Claude Code process that ran the hook."""
    pid = os.getppid()
    for _ in range(8):
        proc = run(["ps", "-o", "ppid=,command=", "-p", str(pid)])
        if proc.returncode != 0 or not proc.stdout.strip():
            return None
        ppid, _, command = proc.stdout.strip().partition(" ")
        first = command.strip().split(" ")[0]
        if os.path.basename(first) == "claude" or "/claude" in first:
            return pid
        try:
            pid = int(ppid)
        except ValueError:
            return None
        if pid <= 1:
            return None
    return None


def tmux_set(option: str, value: str) -> None:
    """Set a pane option on this session's tmux pane, if it runs in one."""
    pane = os.environ.get("TMUX_PANE")
    if not pane:
        return
    run(["tmux", "set", "-p", "-t", pane, option, value])


# --------------------------------------------------------------------------- ownership

def ownership_rules() -> list[tuple[str, str]]:
    """(session-name glob, path glob) pairs from .claude/ownership.tsv in the main checkout."""
    path = main_root() / ".claude" / "ownership.tsv"
    rules = []
    if not path.exists():
        return rules
    for line in path.read_text().splitlines():
        line = line.split("#", 1)[0].rstrip()
        if not line.strip():
            continue
        parts = re.split(r"\t+|\s{2,}", line.strip())
        if len(parts) >= 2:
            rules.append((parts[0], parts[1]))
    return rules


def owns(name: str, rel_path: str) -> bool:
    for who, pattern in ownership_rules():
        if fnmatch.fnmatch(name, who) and fnmatch.fnmatch(rel_path, pattern.replace("$NAME", name)):
            return True
    return False


# --------------------------------------------------------------------------- tickets

TICKET_FIELDS = [
    "key", "type", "title", "epic", "component", "status", "priority", "reporter", "assignee",
    "lead", "links", "created", "updated", "fixed_in", "verify",
]
STATUSES = ["backlog", "todo", "in-progress", "blocked", "in-review", "done", "wontfix"]


def tickets_dir() -> Path:
    d = agentops_dir() / "tickets"
    d.mkdir(parents=True, exist_ok=True)
    return d


def parse_ticket(path: Path) -> dict:
    text = path.read_text()
    head, _, body = text.partition("\n---\n")
    data = {"_path": str(path), "_body": body}
    for line in head.splitlines():
        if ":" in line:
            k, _, v = line.partition(":")
            data[k.strip()] = v.strip()
    return data


def render_ticket(t: dict) -> str:
    head = "\n".join(f"{f}: {t.get(f, '')}".rstrip() for f in TICKET_FIELDS)
    return head + "\n---\n" + t.get("_body", "")


def all_tickets() -> list[dict]:
    return [parse_ticket(p) for p in sorted(tickets_dir().glob(f"{ticket_prefix()}-*.md"))]


def find_ticket(key: str) -> dict | None:
    key = key.upper()
    for p in tickets_dir().glob(f"{key}-*.md"):
        return parse_ticket(p)
    p = tickets_dir() / f"{key}.md"
    return parse_ticket(p) if p.exists() else None


def ticket_links(t: dict) -> list[tuple[str, str]]:
    out = []
    for part in (t.get("links") or "").split(";"):
        part = part.strip()
        m = re.match(rf"(blocks|blocked-by|relates|caused-by|parent)\s+({key_pattern()})", part)
        if m:
            out.append((m.group(1), m.group(2)))
    return out


def fail(msg: str, code: int = 1) -> None:
    print(f"error: {msg}", file=sys.stderr)
    raise SystemExit(code)


# --------------------------------------------------------------------------- handoffs
def handoff_problems(text: str, cwd=None) -> list[str]:
    """What a handoff is missing. Used by the PostToolUse hook and by `ticket move … in-review`,
    so a handoff written any way (Write, Edit or a shell command) is held to the same format."""
    import re as _re
    problems = []
    fields = {k: _re.search(rf"^{k}:\s*(.+)$", text, _re.M) for k in ("TICKET", "COMMIT", "VERIFY", "RESULT")}
    for k, m in fields.items():
        if not m or not m.group(1).strip() or m.group(1).strip().startswith("<"):
            problems.append(f"{k}: missing (a line starting '{k}:')")
    if fields["COMMIT"]:
        sha = fields["COMMIT"].group(1).strip().split()[0]
        if not _re.fullmatch(r"[0-9a-f]{40}", sha):
            problems.append("COMMIT: must be the full 40-character SHA")
        elif git("cat-file", "-e", f"{sha}^{{commit}}", cwd=cwd) is None and \
                git("cat-file", "-e", f"{sha}^{{commit}}", cwd=main_root()) is None:
            problems.append(f"COMMIT: {sha[:10]} is not a commit in this repository")
    if fields["RESULT"] and not _re.search(r"\d+\s+(passed|failed|tests?)|executed=\d+", fields["RESULT"].group(1)):
        problems.append("RESULT: paste the runner's own summary line with counts "
                        "(the VERIFY RESULT line from scripts/verify)")
    if fields["TICKET"] and not _re.search(key_pattern(), fields["TICKET"].group(1)):
        problems.append(f"TICKET: must name a ticket key like {ticket_prefix()}-012")
    return problems


# --------------------------------------------------------------------------- commits
def commits() -> list[dict]:
    """Every commit with its Ticket/Agent/Session lines, read from the whole message: git's own
    %(trailers) sees only the last paragraph, so a Co-Authored-By block after them would hide them."""
    import re as _re
    raw = git("log", "--all", "--format=%H%x1f%aI%x1f%s%x1f%B%x1e", cwd=main_root()) or ""
    out = []
    for rec in raw.split("\x1e"):
        parts = rec.strip("\n").split("\x1f")
        if len(parts) < 4:
            continue
        sha, date, subject, body = parts[0].strip(), parts[1], parts[2], parts[3]
        get = lambda k: ",".join(m.strip() for m in _re.findall(rf"^{k}:[ \t]*(\S.*)$", body, _re.M))
        out.append({"sha": sha, "date": date, "subject": subject, "ticket": get("Ticket"),
                    "agent": get("Agent"), "session": get("Session")})
    return out


def session_end(row: dict, registry: list[dict] | None = None) -> str:
    """How a registry row ended: its time, 'resumed', 'running' or 'crashed'."""
    if row.get("ended_at"):
        return row["ended_at"]
    registry = registry if registry is not None else read_registry()
    later = [r for r in registry if r.get("session_id") == row.get("session_id")
             and r.get("started_at", "") > row.get("started_at", "")]
    if later:
        return "resumed later"
    return "running" if pid_alive(read_state(row.get("session_id", "")).get("pid")) else "crashed"


# --------------------------------------------------------------------------- shared notes

ENTRY = re.compile(r"^- (\S+) · (\S+)(?: · \[([^\]]+)\])? · (.*)$")


def notes_path() -> Path:
    return agentops_dir() / "notes.md"


def read_notes() -> list[dict]:
    path = notes_path()
    if not path.exists():
        return []
    out: list[dict] = []
    for line in path.read_text().splitlines():
        m = ENTRY.match(line)
        if m:
            out.append({"at": m.group(1), "who": m.group(2), "ticket": m.group(3) or "", "text": m.group(4)})
        elif line.startswith("  ") and out:  # a note's later lines are indented
            out[-1]["text"] += "\n" + line[2:]
    return out


def render_note(n: dict) -> str:
    ticket = f" [{n['ticket']}]" if n["ticket"] else ""
    return f"{n['at'][5:16].replace('T', ' ')} {n['who']}{ticket}: " + n["text"].replace("\n", "\n    ")


def unread_notes(name: str, session_id: str, limit: int = 10) -> list[str]:
    """Notes by others since this session last looked; marks them read. Used by the prompt hook."""
    state = read_state(session_id) if session_id else {}
    seen = state.get("notes_seen", "")
    rows = [n for n in read_notes() if n["at"] > seen and n["who"] != name]
    if session_id and rows:
        write_state(session_id, notes_seen=rows[-1]["at"])
    lines = [render_note(n) for n in rows[-limit:]]
    if len(rows) > limit:
        lines.insert(0, f"({len(rows) - limit} older unread notes: agentops/bin/note list)")
    return lines
