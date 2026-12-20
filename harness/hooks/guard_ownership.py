#!/usr/bin/env python3
"""PreToolUse on Edit|Write|MultiEdit|NotebookEdit (Claude Code) and apply_patch (Codex): who may
edit which path. A Codex patch is refused when any file it touches is.

Also runs on Read and Grep, where only the secrets check applies.

Order of checks:
1. .env files (every .env* but .env.example) and the human token: denied to everyone, also reads.
2. agent-factory itself (~/.agent-factory): denied.
3. Protected paths (the `protected` globs in agentops/config): denied.
4. The team's settings and live state (agentops/config, ownership.tsv, roles.tsv, sessions*.tsv,
   state/): denied except to the ops role. Paths inside .worktrees/<name>/ are checked as the
   same path in the main checkout.
5. agentops/tickets/: denied; only af ticket writes tickets.
6. Everything else: allowed. Who works where is a convention (the rules, agentops/ownership.tsv),
   not a prompt.
"""
import json
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))  # this agent-factory version
import agentops_common as c  # noqa: E402


def decide(decision: str, reason: str, data: dict | None = None) -> None:
    if decision == "deny" and data and c.identity()["runtime"] == "codex":
        c.turn_add(data.get("session_id", ""), id=data.get("tool_use_id", ""), refused=reason)
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse",
                                             "permissionDecision": decision,
                                             "permissionDecisionReason": reason}}))
    sys.exit(0)


def is_secret(path: Path) -> bool:
    return (path.name == ".env" or path.name.startswith(".env.") and path.name != ".env.example") \
        or path.name == "human-token"


def check(raw: str, data: dict, reading: bool = False) -> None:
    path = Path(os.path.expanduser(raw))
    if not path.is_absolute():
        path = Path(data.get("cwd") or os.getcwd()) / path
    path = Path(os.path.normpath(path))
    if is_secret(path):
        decide("deny", "Secrets: .env files and the human token are never read or edited by agent "
                       "sessions (rules.md rule 3).", data)
    if reading:
        return
    for home in {Path(os.path.normpath(c.af_home())), Path.home() / ".agent-factory"}:
        try:
            path.relative_to(home)
        except ValueError:
            continue
        decide("deny", "agent-factory itself (~/.agent-factory) is not edited from an agent session.", data)
    root = c.toplevel(data.get("cwd") or None)
    main = c.main_root()
    try:
        rel = str(path.relative_to(root))
    except ValueError:
        try:
            # A worktree session writing into the main checkout (handoffs live there): same rules,
            # relative to the main checkout.
            rel = str(path.relative_to(main))
        except ValueError:
            return  # outside the project entirely (scratch files etc.): not ours to police
    # Decision: no edit asks. Protected paths and tickets are refused; everything else is left to
    # the agent's judgement under the rules. A prompt on every edit trains people to click yes.
    # A path inside another session's worktree gets the same rules as in the main checkout.
    # Rejected: skipping .worktrees/ entirely, which let any path be edited through it.
    parts = Path(rel).parts
    if parts[:1] == (".worktrees",):
        if len(parts) <= 2:
            return
        rel = str(Path(*parts[2:]))
    if c.is_protected(rel):
        decide("deny", f"{rel} is a protected path (agentops/config): never modified (rules.md rule 2).", data)
    if c.is_settings_path(rel) and c.identity()["role"] != "ops":
        decide("deny", f"{rel} is the team's settings or live state: only the ops role edits it "
                       "(through a PR a lead lands), and af's own commands write the rest.", data)
    if rel.startswith("agentops/tickets/"):
        decide("deny", "Tickets change only through af ticket, which records history.", data)


def main() -> None:
    data = json.load(sys.stdin)
    if data.get("cwd") and os.path.isdir(data["cwd"]):
        os.chdir(data["cwd"])  # the repo is found from the session's folder
    tool = data.get("tool_name", "")
    ti = data.get("tool_input") or {}
    if tool in ("Read", "Grep", "Glob"):
        for raw in (ti.get("file_path"), ti.get("path"), ti.get("pattern") if tool == "Glob" else None,
                    ti.get("glob")):
            if raw:
                check(str(raw), data, reading=True)
        return
    for raw in c.edited_paths(tool, ti):
        check(raw, data)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:  # SystemExit (decide) is not an Exception and passes through
        # Decision: fail closed on Codex, where a crashed hook lets the edit run. Claude Code keeps
        # its own deny rules for .env (settings.json), so there a crash stays "no opinion".
        if os.environ.get("AGENT_RUNTIME") == "codex":
            decide("deny", f"The edit guard failed ({type(error).__name__}: {error}); refusing instead "
                           "of letting this edit run unchecked.")
        raise
