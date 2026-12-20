"""Shared helpers for the agent-factory commands (`af …`) and hooks.

Standard library only. The code lives outside any repo (~/.agent-factory/current); the repo is the
one the command runs in. Every repo path is resolved against its *main checkout*, so a session in a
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
HARNESS = LIB_DIR.parent  # this version of agent-factory: bin/, hooks/, agents/, skills/, rules.md
# Decision: the code never lives in the repo it works on, so nothing here may be found from this
# file's location except the harness itself. Rejected: an install copied into every repo, which
# went stale per repo and mixed our code into the team's commits.

# The repo layout this version reads and writes. `format` in agentops/config; a newer repo is refused
# so an older agent-factory never rewrites records it doesn't understand.
FORMAT = 2


def bin_path(name: str) -> Path:
    """One of this version's commands, e.g. bin_path("status")."""
    return HARNESS / "bin" / name


def harness_link() -> Path:
    """The stable path to this harness that sessions are launched with: ~/.agent-factory/current
    when that is this version (an update then reaches running sessions' hooks at their next call),
    else $AF_HOME when it is, else the folder itself (running from a source checkout)."""
    # Decision: launch with the `current` link, not the version folder, as the old in-repo hooks/run
    # ran the main checkout's guards: a guard fix reaches every running session. Rejected: the
    # version folder, which an update prunes from under sessions still using it.
    for candidate in (os.environ.get("AF_HOME"), str(HARNESS.parent.parent / "current")):
        if candidate:
            try:
                if Path(candidate).resolve() == HARNESS:
                    return Path(candidate)
            except OSError:
                pass
    return HARNESS


def env_with_af(env: dict | None = None) -> dict:
    """The environment with this harness's bin first on PATH, so a command line that says `af …`
    (a ticket's verify:, land's steps) runs this version wherever it was started from."""
    env = dict(os.environ if env is None else env)
    first = str(harness_link() / "bin")
    rest = [p for p in env.get("PATH", "").split(os.pathsep) if p and p != first]
    env["PATH"] = os.pathsep.join([first, *rest])
    return env


def claude_args(home: Path | None = None) -> list[str]:
    """What gives a Claude Code session agent-factory without a file of it in the repo."""
    # Decision: flags at launch, verified against Claude Code 2.1: --plugin-dir loads the roles and
    # skills (named agent-factory:<name>), --settings adds our hooks and deny rules to the repo's own
    # (both apply), --append-system-prompt-file adds the rules. Subagents don't get appended text,
    # so the SubagentStart hook hands them the rules. Rejected: copying .claude/ into the repo.
    home = home or harness_link()
    return ["--plugin-dir", str(home), "--settings", str(home / "settings.json"),
            "--append-system-prompt-file", str(home / "rules.md")]


def rules_path() -> Path:
    """The rules every session gets (--append-system-prompt-file; SubagentStart for subagents)."""
    return harness_link() / "rules.md"


def af_command() -> str:
    """How a human or an agent runs agent-factory: `af` on PATH (the launcher puts it there)."""
    return "af"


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
    proc = run(["git", *args], cwd=cwd or None)
    return proc.stdout.strip() if proc.returncode == 0 else None


def toplevel(cwd: Path | str | None = None) -> Path:
    top = git("rev-parse", "--show-toplevel", cwd=cwd)
    return Path(top) if top else Path(cwd or os.getcwd())


def main_root() -> Path:
    """The main checkout of the repo this runs in, even from inside a worktree.

    AGENTOPS_MAIN (set by `af agent` for every session it starts) wins; then git's common dir of
    the current folder; then the current folder.
    """
    env = os.environ.get("AGENTOPS_MAIN")
    if env:
        return Path(env)
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    if common:
        return Path(common).parent
    return Path(os.getcwd())


def agentops_dir() -> Path:
    return main_root() / "agentops"


# --------------------------------------------------------------------------- config

CONFIG_DEFAULTS = {
    "ticket_prefix": "AF",       # tickets are AF-001, AF-002 …
    "main_branch": "main",       # the branch land merges into
    "remote": "origin",          # the git remote land pushes to
    "protected": "",             # space-separated path globs no session may edit (vendored code, fixtures …)
    "tmux_session": "agents",    # the tmux session this repo's team runs in; one per repo
    "format": "1",               # the repo layout (FORMAT); af init writes the current one
    # Codex sessions (runtime codex in roles.tsv, or `agent start … --runtime codex`)
    "codex_model": "",           # model for Codex sessions; empty: Codex's own default
    "codex_sandbox": "workspace-write",  # read-only | workspace-write | danger-full-access
    "codex_approval": "on-request",      # on-request | never
    "codex_network": "yes",      # workspace-write sandbox may reach the network (git push, gh)
    "codex_hook_trust": "bypass",  # bypass: run the project's hooks without /hooks review; review: you trust them in Codex
}


def is_setup(root: Path | None = None) -> bool:
    """A repo is set up for agent-factory when agentops/config exists (`af init` writes it)."""
    return ((root or main_root()) / "agentops" / "config").exists()


def old_install(root: Path | None = None) -> bool:
    """An install from before the code moved out: agent-factory's code is still inside the repo and
    `af migrate` has not run. Migrate writes format = 2 and may keep an edited agentops/bin/agent
    for the team to delete; that leftover is no longer an old install."""
    root = root or main_root()
    if not (root / "agentops" / "bin" / "agent").exists():
        return False
    config = root / "agentops" / "config"
    text = config.read_text() if config.exists() else ""
    m = re.search(r"(?m)^\s*format\s*=\s*(\d+)", text)
    return not m or int(m.group(1)) < FORMAT


def repo_format() -> int:
    try:
        return int(config().get("format") or 1)
    except ValueError:
        return 1


def check_format(old_ok: bool = False) -> None:
    """Refuse a repo written by a newer agent-factory, and (unless old_ok) an old in-repo install,
    whose sessions would run the code inside it instead of this version."""
    if not is_setup():
        return
    have = repo_format()
    if have > FORMAT:
        fail(f"this repo uses agent-factory format {have}; this version ({HARNESS}) reads up to {FORMAT}. "
             "Update agent-factory (open the Mac app, or rerun install.py).")
    if not old_ok and old_install():
        fail("this repo still has agent-factory's code inside it (agentops/bin). Run `af migrate` "
             "(`af migrate --dry-run` lists what it changes) and commit, then try again.")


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


def tmux_session() -> str:
    """The tmux session this repo's team lives in: AGENTOPS_TMUX_SESSION, else `tmux_session` in
    agentops/config, else `agents`."""
    # Decision: a config key, so every session of the repo (and the scripts it runs: agent, msg)
    # agrees without anything exported. Rejected: the environment variable alone, which only the
    # shell that set it saw, so two repos' teams shared one session.
    name = os.environ.get("AGENTOPS_TMUX_SESSION") or config().get("tmux_session", "") or "agents"
    return re.sub(r"[^A-Za-z0-9_-]", "-", name.strip()) or "agents"  # tmux reads . and : as separators


def tmux_target(session: str | None = None) -> str:
    """The exact tmux target for this repo's session. A bare name is a prefix match in tmux: with no
    session called `agents` running, `-t agents` reaches `agents-shop-web`, so one repo's commands
    would land in another repo's team. `=name:` matches that session only, for every command."""
    return f"={session or tmux_session()}:"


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
    """Who this session is, from the environment `af agent` sets at launch.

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
        "runtime": runtime_name(os.environ.get("AGENT_RUNTIME", "")),
    }


def is_registered() -> bool:
    return bool(os.environ.get("AGENT_NAME"))


# --------------------------------------------------------------------------- roles and leads

RUNTIMES = ("claude", "codex")


def runtime_name(value: str) -> str:
    """`claude` or `codex`; anything else (blank, an old roles.tsv's window column) is claude."""
    value = (value or "").strip().lower()
    return value if value in RUNTIMES else "claude"


def roles() -> dict:
    """agentops/roles.tsv: role -> {model, effort, worktree, runtime}."""
    out = {}
    path = main_root() / "agentops" / "roles.tsv"
    if not path.exists():
        return out
    for line in path.read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        parts = line.split()
        # The fifth column was once `window` (unused): any value there that is not a runtime is claude.
        out[parts[0]] = {"model": parts[1], "effort": parts[2], "worktree": parts[3] == "yes",
                         "runtime": runtime_name(parts[4] if len(parts) > 4 else "")}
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
    "model", "effort", "cwd", "branch", "transcript_path", "parent", "lead", "runtime",
]


LOCAL_FIELDS = ["session_id", "started_at", "cwd", "transcript_path"]
LOCAL_ONLY = ("cwd", "transcript_path")  # absolute paths on this machine


def registry_path() -> Path:
    """The shared registry, committed: who ran, when, on which ticket. No paths from your machine."""
    return agentops_dir() / "sessions.tsv"


def local_registry_path() -> Path:
    """This machine's half of the registry, gitignored: each session's folder and transcript."""
    return agentops_dir() / "sessions.local.tsv"


# Decision: split sessions.tsv in two. The shared file is committed and holds no absolute paths
# (cwd is kept relative to the repo, e.g. `.worktrees/eng-api`); sessions.local.tsv holds the
# absolute folder and transcript path, which mean nothing on a teammate's machine. Rejected: one
# committed file with paths from the lead's Mac in it, and one gitignored file, which lost the
# team's history on every fresh clone. Rows join on (session_id, started_at).

def _read_tsv(path: Path) -> list[dict]:
    if not path.exists():
        return []
    lines = path.read_text().splitlines()
    if not lines:
        return []
    header = lines[0].split("\t")
    rows = []
    for line in lines[1:]:
        if not line.strip():
            continue
        values = line.split("\t")
        rows.append(dict(zip(header, values + [""] * (len(header) - len(values)))))
    return rows


def _absolute_cwd(value: str) -> str:
    if not value or os.path.isabs(value):
        return value
    return str((main_root() / value).resolve()) if value != "." else str(main_root())


def _shared_cwd(value: str) -> str:
    """A session folder as the shared file keeps it: relative to the main checkout, or ''."""
    if not value:
        return ""
    if not os.path.isabs(value):
        return value
    try:
        rel = Path(value).resolve().relative_to(main_root().resolve())
    except (ValueError, OSError):
        return ""  # outside the repo: only this machine knows it
    return rel.as_posix() or "."


def read_registry() -> list[dict]:
    rows = _read_tsv(registry_path())
    local = {(r.get("session_id", ""), r.get("started_at", "")): r for r in _read_tsv(local_registry_path())}
    for row in rows:
        mine = local.get((row.get("session_id", ""), row.get("started_at", "")))
        for field in LOCAL_ONLY:
            if mine and mine.get(field):
                row[field] = mine[field]
        row["cwd"] = _absolute_cwd(row.get("cwd", ""))
    return rows


def write_registry(rows: list[dict]) -> None:
    shared = ["\t".join(REGISTRY_FIELDS)]
    local = ["\t".join(LOCAL_FIELDS)]
    for row in rows:
        out = {**row, "cwd": _shared_cwd(str(row.get("cwd", ""))), "transcript_path": ""}
        shared.append("\t".join(str(out.get(f, "")).replace("\t", " ") for f in REGISTRY_FIELDS))
        if any(row.get(f) and os.path.isabs(str(row[f])) for f in LOCAL_ONLY):
            local.append("\t".join(str(row.get(f, "")).replace("\t", " ") for f in LOCAL_FIELDS))
    registry_path().write_text("\n".join(shared) + "\n")
    local_registry_path().write_text("\n".join(local) + "\n")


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


def asked(command: str, tool_use_id: str = "") -> dict:
    """State fields for a session that waits on the human's yes to a command: the call, the
    command itself and the ticket key in it, so a reader (the dashboard, the Mac app) learns what
    is being approved from the state file instead of the terminal."""
    m = re.search(key_pattern(), command or "", re.I)
    return {"asked_tool": tool_use_id, "asked_command": command or "",
            "asked_ticket": m.group(0).upper() if m else ""}


NOT_ASKED = {"asked_tool": "", "asked_command": "", "asked_ticket": ""}  # once it no longer waits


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


AGENT_PROGRAMS = ("claude", "codex")


def find_agent_pid() -> int | None:
    """Walk up from this process to the Claude Code or Codex process that ran the hook."""
    pid = os.getppid()
    for _ in range(8):
        proc = run(["ps", "-o", "ppid=,command=", "-p", str(pid)])
        if proc.returncode != 0 or not proc.stdout.strip():
            return None
        ppid, _, command = proc.stdout.strip().partition(" ")
        first = command.strip().split(" ")[0]
        if os.path.basename(first) in AGENT_PROGRAMS or any(f"/{p}" in first for p in AGENT_PROGRAMS):
            return pid
        try:
            pid = int(ppid)
        except ValueError:
            return None
        if pid <= 1:
            return None
    return None


# Decision: `|` between the fields of a tmux -F format. tmux 3.8 prints a tab in a format as `_`, so
# tab-separated pane lists came back as one field and no pane was found by name. Session and window
# names here never hold `|` (session names are [A-Za-z0-9_.-]).
TMUX_SEP = "|"


def tmux_format(*fields: str) -> str:
    """A list-panes -F format for these fields, e.g. tmux_format("pane_id", "@name")."""
    return TMUX_SEP.join("#{" + f + "}" for f in fields)


def tmux_fields(line: str, count: int) -> list[str]:
    """One line of tmux_format output split back into `count` fields (missing ones are '')."""
    return (line.split(TMUX_SEP, count - 1) + [""] * count)[:count]


def tmux_set(option: str, value: str) -> None:
    """Set a pane option on this session's tmux pane, if it runs in one."""
    pane = os.environ.get("TMUX_PANE")
    if not pane:
        return
    run(["tmux", "set", "-p", "-t", pane, option, value])


# --------------------------------------------------------------------------- ownership

def ownership_rules() -> list[tuple[str, str]]:
    """(session-name glob, path glob) pairs from agentops/ownership.tsv in the main checkout
    (.claude/ownership.tsv in repos set up before the code moved out)."""
    path = main_root() / "agentops" / "ownership.tsv"
    if not path.exists():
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
                        "(the VERIFY RESULT line from af verify)")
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
        lines.insert(0, f"({len(rows) - limit} older unread notes: af note list)")
    return lines


# --------------------------------------------------------------------------- Codex

PATCH_FILE = re.compile(r"^\*\*\* (?:Add|Update|Delete) File: (.+?)\s*$|^\*\*\* Move to: (.+?)\s*$", re.M)


def patch_paths(patch: str) -> list[str]:
    """Every path a Codex apply_patch touches (added, updated, deleted, or moved to), in order."""
    return list(dict.fromkeys(a or b for a, b in PATCH_FILE.findall(patch or "")))


def edited_paths(tool_name: str, tool_input: dict) -> list[str]:
    """The files an edit tool call writes: Claude's Edit/Write/MultiEdit/NotebookEdit, or Codex's apply_patch."""
    tool_input = tool_input or {}
    if tool_name == "apply_patch" or (isinstance(tool_input.get("command"), str)
                                      and "*** Begin Patch" in tool_input["command"]):
        return patch_paths(tool_input.get("command") or tool_input.get("patch") or tool_input.get("input") or "")
    path = tool_input.get("file_path") or tool_input.get("notebook_path") or ""
    return [path] if path else []


def codex_home() -> Path:
    return Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")


def codex_trusts(project: Path) -> bool | None:
    """Whether Codex's user config marks `project` trusted: True, False, or None when it can't tell."""
    path = codex_home() / "config.toml"
    try:
        text = path.read_text()
    except OSError:
        return None
    try:
        import tomllib
        data = tomllib.loads(text)
    except ImportError:  # Python 3.10
        m = re.search(rf'\[projects\."{re.escape(str(project))}"\][^\[]*trust_level\s*=\s*"(\w+)"', text)
        return (m.group(1) == "trusted") if m else False
    except ValueError:
        return None
    entry = (data.get("projects") or {}).get(str(project)) or {}
    return entry.get("trust_level") == "trusted"


# --------------------------------------------------------------------------- per-turn log (Codex)
# Claude Code's conversation log is read back from its transcript at Stop. A Codex transcript does
# not hold the shell commands a turn ran (they sit inside code-mode scripts), so for Codex sessions
# the hooks write the turn down as it happens: the prompt at UserPromptSubmit, each tool call at
# PreToolUse, each refusal from the guard that refused it.

def turn_file(session_id: str) -> Path:
    return state_dir() / f"{session_id}.turn.jsonl"


def turn_start(session_id: str, prompt: str) -> None:
    turn_file(session_id).write_text(json.dumps({"prompt": prompt, "at": now()}) + "\n")


def turn_add(session_id: str, **entry) -> None:
    """Append one event to this turn's log. Hooks run in parallel: one short append each."""
    if not session_id:
        return
    with turn_file(session_id).open("a") as f:
        f.write(json.dumps(entry) + "\n")


def turn_read(session_id: str) -> list[dict]:
    try:
        lines = turn_file(session_id).read_text().splitlines()
    except FileNotFoundError:
        return []
    out = []
    for line in lines:
        try:
            out.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    return out


# --------------------------------------------------------------------------- messages between sessions
# Claude sessions message each other with Claude Code's SendMessage. Codex has nothing that reaches
# another process's session, so af msg carries messages for every runtime: typed into the
# recipient's tmux pane when it is running, otherwise kept in its inbox and shown at its next turn.

MESSAGE_HEAD = re.compile(r"^\[agentops message from ([^\]\s]+)(?: · ([^\]]*))?\]\s*", re.M)


def message_text(sender: str, text: str, ticket: str = "") -> str:
    return f"[agentops message from {sender}{' · ' + ticket if ticket else ''}] {text.strip()}"


def inbox_path(name: str) -> Path:
    return state_dir() / f"inbox-{name}.jsonl"


def inbox_put(name: str, sender: str, text: str, ticket: str = "") -> None:
    with Lock(f"inbox-{name}"):
        with inbox_path(name).open("a") as f:
            f.write(json.dumps({"at": now(), "from": sender, "ticket": ticket, "text": text}) + "\n")


def inbox_take(name: str) -> list[dict]:
    """Every waiting message for `name`, oldest first; the inbox is emptied."""
    path = inbox_path(name)
    if not path.exists():
        return []
    with Lock(f"inbox-{name}"):
        try:
            lines = path.read_text().splitlines()
            path.unlink()
        except FileNotFoundError:
            return []
    out = []
    for line in lines:
        try:
            out.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    return out


def log_message(sender: str, to: str, text: str, status: str = "", msg_id: str = "") -> None:
    """agentops/worklog/<sender>.md: every message between sessions, whichever way it was sent."""
    log = agentops_dir() / "worklog" / f"{sender}.md"
    log.parent.mkdir(parents=True, exist_ok=True)
    with Lock("worklog"):
        with log.open("a") as f:
            f.write(f"\n### {now()} · {sender} → {to}{status}{' · msg ' + msg_id[:8] if msg_id else ''}"
                    f"\n\n{str(text).strip()}\n")


def runtime_of(name: str) -> str:
    """The runtime a session runs on: its registry row, else its role's default."""
    row = latest_by_name(name) or {}
    if row.get("runtime"):
        return runtime_name(row["runtime"])
    return (roles().get(infer_role(name)) or {}).get("runtime", "claude")
