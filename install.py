#!/usr/bin/env python3
"""Install agent-factory into a git repository, or upgrade an earlier install.

  ./install.py <repo> [--prefix KEY] [--protected "glob glob"] [--upgrade] [--dry-run]

Install copies template/ into the repo and never overwrites a file that is already there.
--upgrade overwrites only the harness's code (hooks, agentops/bin, agentops/lib, scripts/verify,
scripts/secret-scan, role prompts and skills); your settings, roles, tickets and records are kept.

Existing files are merged, not replaced:
- .claude/settings.json: agent-factory's hooks and deny rules are added next to yours.
- .codex/hooks.json: the same for Codex sessions (agent-factory's own entries are refreshed on --upgrade).
- CLAUDE.md: the rules go in CLAUDE.agent-factory.md, and CLAUDE.md gets an `@CLAUDE.agent-factory.md`
  import line (Claude Code reads imported files as part of CLAUDE.md).
- AGENTS.md (read by Codex): a marked agent-factory section pointing to the same rules.
- .agents/skills (where Codex finds skills): a link to .claude/skills, or one link per skill if
  the folder exists already.
- .gitignore: the lines agent-factory needs are appended.

Standard library only (Python 3.10+).
"""
from __future__ import annotations

import argparse
import json
import re
import shutil
import stat
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
TEMPLATE = HERE / "template"
RULES = "CLAUDE.agent-factory.md"
IMPORT_LINE = f"@{RULES}"
CODEX_HOOKS = ".codex/hooks.json"
MERGED = {".claude/settings.json", CODEX_HOOKS, "CLAUDE.md", RULES}
AGENTS_START, AGENTS_END = "<!-- agent-factory: start (install.py rewrites this section) -->", "<!-- agent-factory: end -->"
AGENTS_SECTION = f"""{AGENTS_START}
## agent-factory

This repository runs agent-factory: a team of Claude Code and Codex sessions working a ticket
board. Its rules are in `CLAUDE.agent-factory.md` and apply to every Codex session here; how they
map to Codex (messages, skills, approvals) is in `agentops/codex.md`. Sessions started with
`agentops/bin/agent` get both at launch. If you were started by hand, read both before you change
anything, and treat yourself as a human-driven session (no ticket, no team).
{AGENTS_END}
"""
# Code that --upgrade replaces. Everything else under template/ is the project's own once installed.
CODE = (".claude/hooks/", ".claude/agents/", ".claude/skills/", "agentops/bin/", "agentops/lib/",
        "agentops/README.md", "agentops/codex.md", ".codex/rules/agent-factory.rules",
        "scripts/verify", "scripts/secret-scan", RULES)
GITIGNORE = ["# agent-factory", ".env", "**/.env", "!.env.example", "agentops/state/", ".worktrees/",
             "claude-code-transcripts/", "__pycache__/"]
EXECUTABLE = ("scripts/verify", "scripts/secret-scan", ".claude/hooks/run")


def template_files() -> list[str]:
    out = []
    for path in sorted(TEMPLATE.rglob("*")):
        rel = path.relative_to(TEMPLATE).as_posix()
        if path.is_file() and "__pycache__" not in rel and not rel.endswith(".pyc"):
            out.append(rel)
    return out


def is_code(rel: str) -> bool:
    return rel.startswith(CODE) or rel in CODE


def copy(rel: str, target: Path, dry: bool, log: list[str], why: str) -> None:
    log.append(f"{why:9} {rel}")
    if dry:
        return
    dest = target / rel
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(TEMPLATE / rel, dest)
    if rel.startswith("agentops/bin/") or rel in EXECUTABLE:
        dest.chmod(dest.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def merge_settings(target: Path, dry: bool, log: list[str]) -> None:
    """Add the template's hooks and deny rules to an existing settings.json; keep everything else."""
    ours = json.loads((TEMPLATE / ".claude/settings.json").read_text())
    path = target / ".claude/settings.json"
    if not path.exists():
        return copy(".claude/settings.json", target, dry, log, "add")
    theirs = json.loads(path.read_text())
    before = json.dumps(theirs, sort_keys=True)
    deny = theirs.setdefault("permissions", {}).setdefault("deny", [])
    deny += [rule for rule in ours["permissions"]["deny"] if rule not in deny]
    hooks = theirs.setdefault("hooks", {})
    for event, groups in ours["hooks"].items():
        have = hooks.setdefault(event, [])
        for group in groups:
            if group not in have:
                have.append(group)
    for key, value in ours.items():
        theirs.setdefault(key, value)
    if json.dumps(theirs, sort_keys=True) == before:
        return
    log.append(f"{'merge':9} .claude/settings.json")
    if not dry:
        path.write_text(json.dumps(theirs, indent=2) + "\n")


def ours(group: dict) -> bool:
    """A Codex hook group agent-factory wrote (any version)."""
    return any(".claude/hooks/run" in h.get("command", "") for h in group.get("hooks", []))


def merge_codex_hooks(target: Path, upgrade: bool, dry: bool, log: list[str]) -> None:
    """Add agent-factory's Codex hooks to an existing .codex/hooks.json; on --upgrade, replace the
    ones an earlier version added. Hooks of your own are kept."""
    path = target / CODEX_HOOKS
    if not path.exists():
        return copy(CODEX_HOOKS, target, dry, log, "add")
    mine = json.loads((TEMPLATE / CODEX_HOOKS).read_text())["hooks"]
    theirs = json.loads(path.read_text())
    before = json.dumps(theirs, sort_keys=True)
    hooks = theirs.setdefault("hooks", {})
    for event, groups in mine.items():
        have = hooks.setdefault(event, [])
        if upgrade:
            have[:] = [g for g in have if not ours(g)]
        for group in groups:
            if group not in have:
                have.append(group)
    if json.dumps(theirs, sort_keys=True) == before:
        return
    log.append(f"{'merge':9} {CODEX_HOOKS}")
    if not dry:
        path.write_text(json.dumps(theirs, indent=2) + "\n")


def merge_agents_md(target: Path, dry: bool, log: list[str]) -> None:
    path = target / "AGENTS.md"
    text = path.read_text() if path.exists() else ""
    if AGENTS_SECTION in text:
        return
    pattern = re.compile(re.escape(AGENTS_START) + r".*?" + re.escape(AGENTS_END) + r"\n?", re.S)
    if pattern.search(text):
        new, why = pattern.sub(lambda _: AGENTS_SECTION, text), "upgrade"
    else:
        new, why = (text.rstrip() + "\n\n" if text else "") + AGENTS_SECTION, "merge" if text else "add"
    log.append(f"{why:9} AGENTS.md (agent-factory section)")
    if not dry:
        path.write_text(new)


def link_skills(target: Path, dry: bool, log: list[str]) -> None:
    """Codex finds skills in .agents/skills: point it at .claude/skills, the one copy."""
    # Decision: links, not copies, so a skill edited in .claude/skills is the one both runtimes read.
    # Rejected: copying at install, which left Codex on the old text after every edit.
    skills = target / ".agents" / "skills"
    if skills.is_symlink() or not (TEMPLATE / ".claude" / "skills").is_dir():
        return
    if not skills.exists():
        log.append(f"{'link':9} .agents/skills -> ../.claude/skills")
        if not dry:
            skills.parent.mkdir(parents=True, exist_ok=True)
            skills.symlink_to(Path("..") / ".claude" / "skills", target_is_directory=True)
        return
    for skill in sorted((TEMPLATE / ".claude" / "skills").iterdir()):
        link = skills / skill.name
        if skill.is_dir() and not link.exists() and not link.is_symlink():
            log.append(f"{'link':9} .agents/skills/{skill.name} -> ../../.claude/skills/{skill.name}")
            if not dry:
                link.symlink_to(Path("..") / ".." / ".claude" / "skills" / skill.name, target_is_directory=True)


def merge_claude_md(target: Path, upgrade: bool, dry: bool, log: list[str]) -> None:
    rules = target / RULES
    if not rules.exists() or upgrade:
        copy(RULES, target, dry, log, "upgrade" if rules.exists() else "add")
    path = target / "CLAUDE.md"
    text = path.read_text() if path.exists() else ""
    if IMPORT_LINE in text:
        return
    log.append(f"{'merge' if text else 'add':9} CLAUDE.md (imports {RULES})")
    if not dry:
        path.write_text((text.rstrip() + "\n\n" if text else "") + IMPORT_LINE + "\n")


def merge_gitignore(target: Path, dry: bool, log: list[str]) -> None:
    path = target / ".gitignore"
    have = path.read_text().splitlines() if path.exists() else []
    missing = [line for line in GITIGNORE if line not in have]
    if missing == ["# agent-factory"] or not missing:
        return
    log.append(f"{'merge':9} .gitignore (+{len(missing)} lines)")
    if not dry:
        path.write_text("\n".join(have + ([""] if have else []) + missing) + "\n")


def session_name(target: Path) -> str:
    """A tmux session name for this repo's team: agents-<folder>, in characters tmux accepts."""
    return "agents-" + (re.sub(r"[^A-Za-z0-9_-]+", "-", target.name).strip("-") or "repo")


def set_config(target: Path, prefix: str | None, protected: str | None, dry: bool, log: list[str],
               tmux_session: str | None = None) -> None:
    path = target / "agentops/config"
    if dry or not path.exists():
        return
    text = path.read_text()
    if tmux_session:
        text = re.sub(r"(?m)^tmux_session\s*=.*$", f"tmux_session = {tmux_session}", text)
        log.append(f"{'config':9} tmux_session = {tmux_session}")
    if prefix:
        text = re.sub(r"(?m)^ticket_prefix\s*=.*$", f"ticket_prefix = {prefix.upper()}", text)
        log.append(f"{'config':9} ticket_prefix = {prefix.upper()}")
    if protected is not None:
        text = re.sub(r"(?m)^protected\s*=.*$", f"protected = {protected}", text)
        log.append(f"{'config':9} protected = {protected}")
    path.write_text(text)


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("repo", help="path to the git repository to install into")
    p.add_argument("--prefix", help="ticket key prefix, e.g. WEB (default AF)")
    p.add_argument("--protected", help='space-separated path globs no session may edit, e.g. "vendor/*"')
    p.add_argument("--tmux-session", help="the tmux session this repo's team runs in "
                                          "(default on a new install: agents-<repo folder>)")
    p.add_argument("--upgrade", action="store_true", help="overwrite the harness's code with this version")
    p.add_argument("--dry-run", action="store_true", help="list what would change; change nothing")
    a = p.parse_args()
    if a.prefix and not re.fullmatch(r"[A-Za-z][A-Za-z0-9]{0,9}", a.prefix):
        p.error("--prefix: letters and digits, starting with a letter, at most 10")
    if a.tmux_session and not re.fullmatch(r"[A-Za-z0-9_-]+", a.tmux_session):
        p.error("--tmux-session: letters, digits, - and _ only")
    target = Path(a.repo).expanduser().resolve()
    top = subprocess.run(["git", "-C", str(target), "rev-parse", "--show-toplevel"],
                         capture_output=True, text=True)
    if top.returncode != 0:
        p.error(f"{target} is not a git repository (run `git init` there first)")
    target = Path(top.stdout.strip())
    log: list[str] = []
    # Decision: a new install gets its own tmux session, so a second repo's team never lands in the
    # first one's windows. An existing config keeps what it has (`agents` if it predates the key).
    fresh_config = not (target / "agentops/config").exists()
    for rel in template_files():
        if rel in MERGED:
            continue
        exists = (target / rel).exists()
        if not exists:
            copy(rel, target, a.dry_run, log, "add")
        elif a.upgrade and is_code(rel):
            copy(rel, target, a.dry_run, log, "upgrade")
    merge_settings(target, a.dry_run, log)
    merge_codex_hooks(target, a.upgrade, a.dry_run, log)
    merge_claude_md(target, a.upgrade, a.dry_run, log)
    merge_agents_md(target, a.dry_run, log)
    link_skills(target, a.dry_run, log)
    merge_gitignore(target, a.dry_run, log)
    set_config(target, a.prefix, a.protected, a.dry_run, log,
               a.tmux_session or (session_name(target) if fresh_config else None))
    print("\n".join(log) if log else "nothing to do: already installed (use --upgrade for a newer version)")
    if not a.dry_run and log:
        print(f"\nagent-factory installed in {target}.")
        print("Next: fill in 'The project' in CLAUDE.agent-factory.md, review agentops/config, commit,")
        print("(for Codex sessions: open codex in the repo once and trust it, so it loads .codex/),")
        print("then run  agentops/bin/agent up --open  (or say 'resume' to Claude in that repo).")
    missing = [tool for tool in ("git", "tmux", "claude", "gh") if shutil.which(tool) is None]
    if missing:
        print(f"\nnote: not on PATH here: {', '.join(missing)} (see the README's requirements)")
    if shutil.which("codex") is None:
        print("note: codex is not on PATH: Codex sessions (runtime codex) need the Codex CLI")
    return 0


if __name__ == "__main__":
    sys.exit(main())
