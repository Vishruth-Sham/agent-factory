"""Setting a repo up for agent-factory (`af init`) and moving an old in-repo install out (`af migrate`).

A set-up repo holds only the team's records and settings: agentops/config, roles.tsv, ownership.tsv,
the record folders, and a few .gitignore lines. No code. Standard library only.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

HARNESS = Path(__file__).resolve().parent.parent
TEMPLATE = HARNESS / "repo-template"
KNOWN = HARNESS / "lib" / "known_files.tsv"

# Committed: the team's history. Ignored: what only means something on this machine, and runtime.
GITIGNORE = ["# agent-factory", ".env", "**/.env", "!.env.example", "agentops/state/", ".worktrees/",
             "claude-code-transcripts/", "__pycache__/", "agentops/sessions.local.tsv",
             "agentops/away-minutes", "agentops/transcript-dirs.txt"]
LOCAL_FILES = ("agentops/away-minutes", "agentops/transcript-dirs.txt")

# What an install from before the code moved out put in the repo, and `af migrate` takes away.
OLD_CODE_DIRS = (".claude/hooks/", ".claude/agents/", ".claude/skills/", "agentops/bin/", "agentops/lib/")
OLD_CODE_FILES = ("agentops/README.md", "agentops/codex.md", ".codex/rules/agent-factory.rules",
                  "scripts/verify", "scripts/secret-scan")
OLD_RULES = "CLAUDE.agent-factory.md"
OLD_IMPORT = f"@{OLD_RULES}"
AGENTS_SECTION = re.compile(r"\n*<!-- agent-factory: start[^>]*-->.*?<!-- agent-factory: end -->\n?", re.S)
PROJECT_SECTION = re.compile(r"^## The project\n.*?(?=^## |\Z)", re.S | re.M)


# --------------------------------------------------------------------------- small helpers

def sha(text: str | bytes) -> str:
    return hashlib.sha256(text.encode() if isinstance(text, str) else text).hexdigest()


def without_project(text: str) -> str:
    """The old rules file without its `## The project` section, which each team filled in."""
    return PROJECT_SECTION.sub("", text)


def project_section(text: str) -> str:
    """The team's `## The project` section from the old rules file, or '' if it is still the template's."""
    m = PROJECT_SECTION.search(text)
    if not m:
        return ""
    body = m.group(0).strip()
    if "_one paragraph_" in body and "_path or link_" in body:
        return ""  # never filled in
    return body + "\n"


def known_files() -> dict[str, set[str]]:
    """path -> sha256 of every version an old install could have written (the rules file without
    its project section)."""
    out: dict[str, set[str]] = {}
    if KNOWN.exists():
        for line in KNOWN.read_text().splitlines():
            if line and not line.startswith("#"):
                digest, path = line.split("\t", 1)
                out.setdefault(path, set()).add(digest)
    return out


def git(root: Path, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True)


def main_checkout(path: Path) -> Path | None:
    """The main checkout of the repo at `path`, or None when it is not a git repo."""
    r = git(path, "rev-parse", "--path-format=absolute", "--git-common-dir")
    return Path(r.stdout.strip()).parent if r.returncode == 0 else None


def main_branch(root: Path) -> str:
    """The branch work lands on: the remote's default, else `main` if it exists, else `master` if it
    exists, else (no commits yet) the branch the first commit will be on."""
    remote = git(root, "symbolic-ref", "--short", "refs/remotes/origin/HEAD")
    if remote.returncode == 0:
        return remote.stdout.strip().removeprefix("origin/")
    for name in ("main", "master"):
        if git(root, "show-ref", "--verify", "--quiet", f"refs/heads/{name}").returncode == 0:
            return name
    if git(root, "rev-parse", "--verify", "--quiet", "HEAD").returncode == 0:
        return "main"  # commits, but on neither: leave the template's value for the human to set
    unborn = git(root, "symbolic-ref", "--short", "HEAD")
    return unborn.stdout.strip() or "main"


def tracked(root: Path, rel: str) -> bool:
    return git(root, "ls-files", "--error-unmatch", "--", rel).returncode == 0


def session_name(root: Path) -> str:
    """A tmux session name for this repo's team: agents-<folder>-<4 hex of its path>, in characters
    tmux accepts."""
    # Decision: a short hash of the absolute path, so two repos with the same folder name (two
    # clones of `web`) get different sessions. Rejected: the folder name alone, which put both
    # teams in one session where af answer and af msg reached the other repo's agents.
    import hashlib
    tag = hashlib.sha256(str(root.resolve()).encode()).hexdigest()[:4]
    return "agents-" + (re.sub(r"[^A-Za-z0-9_-]+", "-", root.name).strip("-") or "repo") + "-" + tag


class Plan:
    """What init or migrate does, listed before (dry run) or as it is done."""

    def __init__(self, root: Path, dry: bool):
        self.root, self.dry, self.lines, self.kept = root, dry, [], []

    def say(self, what: str, rel: str) -> None:
        self.lines.append(f"{what:9} {rel}")

    def write(self, rel: str, text: str, what: str = "write") -> None:
        self.say(what, rel)
        if not self.dry:
            path = self.root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)

    def copy(self, src: Path, rel: str) -> None:
        self.say("add", rel)
        if not self.dry:
            dest = self.root / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dest)

    def remove(self, rel: str) -> None:
        self.say("remove", rel)
        if not self.dry:
            path = self.root / rel
            if path.is_symlink() or path.is_file():
                path.unlink()
            elif path.is_dir():
                shutil.rmtree(path)

    def move(self, rel: str, to: str) -> None:
        self.say("move", f"{rel} -> {to}")
        if not self.dry:
            (self.root / to).parent.mkdir(parents=True, exist_ok=True)
            (self.root / rel).replace(self.root / to)


# --------------------------------------------------------------------------- init

def set_config(text: str, key: str, value: str) -> str:
    """Set `key = value` in agentops/config text, adding the line if the key is missing."""
    line = f"{key} = {value}"
    if re.search(rf"(?m)^{re.escape(key)}\s*=", text):
        return re.sub(rf"(?m)^{re.escape(key)}\s*=.*$", lambda _: line, text)
    return text.rstrip("\n") + f"\n\n{line}\n"


def merge_gitignore(plan: Plan) -> None:
    path = plan.root / ".gitignore"
    have = path.read_text().splitlines() if path.exists() else []
    missing = [line for line in GITIGNORE if line not in have]
    if not missing or missing == ["# agent-factory"]:
        return
    plan.write(".gitignore", "\n".join(have + ([""] if have else []) + missing) + "\n",
               f"{'merge' if have else 'add'}")


def init(root: Path, prefix: str | None = None, protected: str | None = None,
         tmux_session: str | None = None, dry: bool = False) -> Plan:
    """Write the settings files, empty record folders and .gitignore lines. Never code, never an
    existing file (an existing agentops/config gets only the keys asked for)."""
    plan = Plan(root, dry)
    fresh = not (root / "agentops" / "config").exists()
    for src in sorted(TEMPLATE.rglob("*")):
        rel = src.relative_to(TEMPLATE).as_posix()
        if src.is_file() and "__pycache__" not in rel and not (root / rel).exists():
            plan.copy(src, rel)
    config = root / "agentops" / "config"
    text = config.read_text() if config.exists() else (TEMPLATE / "agentops" / "config").read_text()
    new = text
    branch = main_branch(root)
    for key, value in (("tmux_session", tmux_session or (session_name(root) if fresh else None)),
                       ("main_branch", branch if fresh and branch != "main" else None),
                       ("ticket_prefix", prefix.upper() if prefix else None), ("protected", protected)):
        if value is not None:
            new = set_config(new, key, value)
            plan.say("config", f"{key} = {value}")
    if new != text and not dry:
        config.write_text(new)
    merge_gitignore(plan)
    return plan


# --------------------------------------------------------------------------- migrate

def old_prefix(root: Path) -> str:
    """The ticket prefix of an install older than agentops/config: config.tsv's ticket_prefix,
    else the prefix most ticket files carry, else empty (the template's default stays)."""
    old = root / "agentops" / "config.tsv"
    if old.exists():
        for line in old.read_text().splitlines():
            parts = line.split("#", 1)[0].split()
            if len(parts) >= 2 and parts[0] == "ticket_prefix":
                return parts[1].upper()
    counts: dict[str, int] = {}
    for f in (root / "agentops" / "tickets").glob("*-*.md"):
        m = re.match(r"([A-Za-z][A-Za-z0-9]*)-\d+", f.name)
        if m:
            counts[m.group(1).upper()] = counts.get(m.group(1).upper(), 0) + 1
    return max(counts, key=counts.get) if counts else ""


def team_running(root: Path) -> list[str]:
    """Sessions of this repo that are still running (live pid in their state file), by name."""
    import sys
    sys.path.insert(0, str(HARNESS / "lib"))
    import agentops_common as c
    out = []
    for f in sorted((root / "agentops" / "state").glob("*.json")):
        try:
            st = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        if st.get("state") != "ended" and st.get("pid") and c.pid_alive(st["pid"]):
            out.append(st.get("name") or st.get("session_id", f.stem)[:8])
    return out


def old_code(root: Path) -> list[str]:
    """Every file of an old install that is still in the repo, as repo-relative paths."""
    out = []
    for d in OLD_CODE_DIRS:
        base = root / d
        if base.is_dir():
            out += [p.relative_to(root).as_posix() for p in sorted(base.rglob("*"))
                    if (p.is_file() or p.is_symlink()) and "__pycache__" not in p.parts and p.suffix != ".pyc"]
    out += [f for f in OLD_CODE_FILES if (root / f).is_file()]
    return out


def unchanged(root: Path, rel: str, known: dict[str, set[str]]) -> bool:
    return sha((root / rel).read_bytes()) in known.get(rel, set())


def strip_hooks(settings: dict, marker: str) -> bool:
    """Take out the hook groups whose command contains `marker`; True if any were."""
    hooks = settings.get("hooks") or {}
    changed = False
    for event in list(hooks):
        keep = [g for g in hooks[event] if not any(marker in h.get("command", "") for h in g.get("hooks", []))]
        if keep != hooks[event]:
            changed = True
            if keep:
                hooks[event] = keep
            else:
                del hooks[event]
    if "hooks" in settings and not settings["hooks"]:
        del settings["hooks"]
    return changed


def migrate(root: Path, dry: bool = False) -> Plan:
    """Take an old install's code out of the repo. Records are never touched; files you edited are
    kept and listed; the result is one commit for the lead to make."""
    plan = Plan(root, dry)
    known = known_files()

    # 1. code: removed when it is a version we shipped, kept and listed when someone edited it
    for rel in old_code(root):
        if (root / rel).is_symlink() or unchanged(root, rel, known):
            plan.remove(rel)
        else:
            plan.kept.append(rel)
    for link in (root / ".agents" / "skills",):
        if link.is_symlink():
            plan.remove(link.relative_to(root).as_posix())
        elif link.is_dir():
            for child in sorted(link.iterdir()):
                if child.is_symlink() and ".claude/skills" in os.readlink(child):
                    plan.remove(child.relative_to(root).as_posix())

    # 2. the rules: the team's project section moves into CLAUDE.md, the rest goes
    rules = root / OLD_RULES
    project = ""
    if rules.exists():
        text = rules.read_text()
        project = project_section(text)
        if sha(without_project(text)) in known.get(OLD_RULES, set()):
            plan.remove(OLD_RULES)
        else:
            plan.kept.append(OLD_RULES)
    claude_md = root / "CLAUDE.md"
    if claude_md.exists() or project:
        text = claude_md.read_text() if claude_md.exists() else ""
        lines = [line for line in text.splitlines() if line.strip() != OLD_IMPORT]
        new = "\n".join(lines).strip()
        if project and "## The project" not in new:
            new = (new + "\n\n" if new else "") + project.strip()
        new = new + "\n" if new else ""
        if new != text:
            if new:
                plan.write("CLAUDE.md", new, "update")
            else:
                plan.remove("CLAUDE.md")

    # 3. settings files: our hooks out, everything of yours (deny rules for .env included) stays
    settings = root / ".claude" / "settings.json"
    if settings.exists():
        try:
            data = json.loads(settings.read_text())
        except ValueError:
            data = None
        if data is not None and strip_hooks(data, ".claude/hooks/run"):
            plan.write(".claude/settings.json", json.dumps(data, indent=2) + "\n", "update")
    codex_hooks = root / ".codex" / "hooks.json"
    if codex_hooks.exists():
        try:
            data = json.loads(codex_hooks.read_text())
        except ValueError:
            data = None
        if data is not None and strip_hooks(data, ".claude/hooks/run"):
            if data.get("hooks") or set(data) - {"hooks"}:
                plan.write(".codex/hooks.json", json.dumps(data, indent=2) + "\n", "update")
            else:
                plan.remove(".codex/hooks.json")
    agents_md = root / "AGENTS.md"
    if agents_md.exists():
        text = agents_md.read_text()
        new = AGENTS_SECTION.sub("\n", text).strip()
        if new != text.strip():
            if new:
                plan.write("AGENTS.md", new + "\n", "update")
            else:
                plan.remove("AGENTS.md")

    # 4. team settings: ownership moves next to config; config gets the new format
    if (root / ".claude" / "ownership.tsv").exists() and not (root / "agentops" / "ownership.tsv").exists():
        plan.move(".claude/ownership.tsv", "agentops/ownership.tsv")
    config = root / "agentops" / "config"
    if not config.exists():
        # installs older than agentops/config: config.tsv, or nothing (the prefix lives in the
        # ticket keys). Without this file every ticket would read as another project's.
        text = (TEMPLATE / "agentops" / "config").read_text()
        prefix = old_prefix(root)
        if prefix:
            text = set_config(text, "ticket_prefix", prefix)
        text = set_config(text, "tmux_session", session_name(root))
        plan.write("agentops/config", text, "add")
        if (root / "agentops" / "config.tsv").exists():
            plan.remove("agentops/config.tsv")
    else:
        text = config.read_text()
        import sys
        sys.path.insert(0, str(HARNESS / "lib"))
        import agentops_common as c
        new = set_config(text, "format", str(c.FORMAT))
        if new != text:
            plan.write("agentops/config", new, "update")

    # settings files and record folders the old install never had (none is ever overwritten)
    for src in sorted(TEMPLATE.rglob("*")):
        rel = src.relative_to(TEMPLATE).as_posix()
        moved = rel == "agentops/ownership.tsv" and (root / ".claude" / "ownership.tsv").exists()
        if src.is_file() and "__pycache__" not in rel and rel != "agentops/config" and not moved \
                and not (root / rel).exists():
            plan.copy(src, rel)

    # 5. the registry: absolute paths move to the gitignored sessions.local.tsv
    if needs_split(root):
        plan.say("split", "agentops/sessions.tsv -> + agentops/sessions.local.tsv (gitignored)")
        if not dry:
            split_registry(root)

    # 6. machine-only files stop being committed (they stay on disk)
    for rel in LOCAL_FILES:
        if tracked(root, rel):
            plan.say("untrack", rel)
            if not dry:
                git(root, "rm", "--cached", "-q", "--", rel)
    merge_gitignore(plan)

    if not dry:
        for d in [*OLD_CODE_DIRS, ".codex/rules/", ".codex/", ".agents/", "scripts/"]:
            prune_empty(root / d)
    return plan


def needs_split(root: Path) -> bool:
    """True when the shared sessions.tsv still holds paths from this machine."""
    path = root / "agentops" / "sessions.tsv"
    if not path.exists():
        return False
    lines = path.read_text().splitlines()
    header = lines[0].split("\t") if lines else []
    for line in lines[1:]:
        row = dict(zip(header, line.split("\t")))
        if row.get("transcript_path") or os.path.isabs(row.get("cwd", "")):
            return True
    return False


def split_registry(root: Path) -> None:
    import sys
    sys.path.insert(0, str(HARNESS / "lib"))
    import agentops_common as c
    old = os.environ.get("AGENTOPS_MAIN")
    os.environ["AGENTOPS_MAIN"] = str(root)
    try:
        with c.Lock("registry"):
            c.write_registry(c.read_registry())
    finally:
        if old is None:
            os.environ.pop("AGENTOPS_MAIN", None)
        else:
            os.environ["AGENTOPS_MAIN"] = old


def prune_empty(path: Path) -> None:
    """Remove `path` and the folders under it if nothing but empty folders is left."""
    if not path.is_dir() or path.is_symlink():
        return
    for child in sorted(path.iterdir()):
        prune_empty(child)
    try:
        path.rmdir()
    except OSError:
        pass
