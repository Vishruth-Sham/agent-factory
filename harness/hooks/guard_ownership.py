#!/usr/bin/env python3
"""PreToolUse on Edit|Write|MultiEdit|NotebookEdit (Claude Code) and apply_patch (Codex): who may
edit which path. A Codex patch is refused when any file it touches is.

Order of checks:
1. .env files: denied to everyone.
2. Protected paths (the `protected` globs in agentops/config): denied.
3. agentops/tickets/: denied; only af ticket writes tickets.
4. Everything else: allowed. Who works where is a convention (the rules, agentops/ownership.tsv),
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


def check(raw: str, data: dict) -> None:
    path = Path(raw)
    if not path.is_absolute():
        path = Path(data.get("cwd") or os.getcwd()) / path
    path = Path(os.path.normpath(path))
    if path.name == ".env" or path.name.startswith(".env.") and path.name != ".env.example":
        decide("deny", "Secrets: .env files are never read or edited by agent sessions (CLAUDE.md rule 3).", data)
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
    # the agent's judgement under CLAUDE.md. A prompt on every edit trains people to click yes.
    if rel.startswith(".worktrees/"):
        return
    if c.is_protected(rel):
        decide("deny", f"{rel} is a protected path (agentops/config): never modified (CLAUDE.md rule 2).", data)
    if rel.startswith("agentops/tickets/"):
        decide("deny", "Tickets change only through af ticket, which records history.", data)


def main() -> None:
    data = json.load(sys.stdin)
    if data.get("cwd") and os.path.isdir(data["cwd"]):
        os.chdir(data["cwd"])  # the repo is found from the session's folder
    for raw in c.edited_paths(data.get("tool_name", ""), data.get("tool_input") or {}):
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
