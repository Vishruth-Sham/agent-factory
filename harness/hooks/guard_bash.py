#!/usr/bin/env python3
"""PreToolUse on Bash: secrets, staging, test evidence, destructive operations, commit provenance.

deny  reading or printing .env; `git add -A|.|--all|-u`; `git commit -a`; a test run piped to
      tail/head; force push; a shell write to a protected path (agentops/config); a commit without
      Ticket:/Agent:/Session: trailers (registered sessions); a commit whose staged changes
      contain a secret value.
ask   closing a ticket: a real `af land` run, `ticket move <key> done` or `ticket close <key>`.

Codex sessions (AGENT_RUNTIME=codex) get the same denies. Codex hooks cannot ask, so the two gates
work the Codex way: .codex/rules/agent-factory.rules makes Codex itself ask the human before
`af land` and `af ticket close`, and this guard refuses any other spelling of
them (a wrapper, a chain, `ticket move … done`) so the rule always sees the command.
"""
import json
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

HARNESS = Path(__file__).resolve().parents[1]  # this agent-factory version (outside the repo)
sys.path.insert(0, str(HARNESS / "lib"))
c = sl = None  # imported in load_helpers(): an import error must reach the fail-closed handler
DATA: dict = {}  # this call's hook input


def load_helpers() -> None:
    global c, sl
    import agentops_common
    import shell_lines
    c, sl = agentops_common, shell_lines


TEST_RUNNERS = r"(pytest|py\.test|unittest|af verify|npm (run )?test|pnpm test|yarn test|bun test|vitest|jest|go test|cargo test|make test|node --test)"


def codex() -> bool:
    return os.environ.get("AGENT_RUNTIME") == "codex"


def decide(decision: str, reason: str) -> None:
    if codex():
        # Codex has no "ask" from a hook (it counts as a failed hook, and the command runs): a guard
        # that would ask refuses instead. The gates that need the human go through Codex's own
        # approval prompt (codex_gate below).
        if decision == "ask":
            decision = "deny"
        if decision == "deny" and DATA and c is not None:
            try:
                c.turn_add(DATA.get("session_id", ""), id=DATA.get("tool_use_id", ""), refused=reason)
            except OSError:
                pass
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse",
                                             "permissionDecision": decision,
                                             "permissionDecisionReason": reason}}))
    sys.exit(0)


def mark_waiting(data: dict, reason: str) -> None:
    """Show the session as waiting on the human before the prompt appears (status --needs-me).
    # Decision: Claude Code's Notification hook alone can miss a guard's ask, so the guard that
    # asks says so itself. A dashboard write must never block the ask."""
    sid = data.get("session_id")
    if not sid or c is None:
        return
    try:
        command = str((data.get("tool_input") or {}).get("command", ""))
        c.write_state(sid, state="waiting for you", since=c.now(), last_action=reason[:90],
                      **c.asked(command, data.get("tool_use_id", "")))
        c.tmux_set("@status", "WAITING FOR YOU")
    except OSError:
        pass


def segments(cmd: str) -> list[str]:
    """Split a shell line into simple commands on ; && || and newlines (pipes kept together)."""
    return [s.strip() for s in re.split(r"(?:;|&&|\|\||\n)", cmd) if s.strip()]


WORD = r"""(?:"[^"]*"|'[^']*'|(?:\\.|[^\s"';&|])+)"""  # one shell word, possibly quoted
GIT_GLOBALS = re.compile(
    rf"\bgit(?:\s+(?:-[Cc]\s+{WORD}|--(?:git-dir|work-tree|namespace)(?:=|\s+){WORD}|--no-pager|-P))+(?=\s)")


def without_git_globals(text: str) -> str:
    """`git -C dir push` → `git push`, so every git rule sees the subcommand."""
    return GIT_GLOBALS.sub("git", text)


def folder(word: str, base: str | None) -> str | None:
    """The folder a shell word names, or None when it can't be known before the shell runs."""
    if "$" in word or "`" in word:
        return None
    path = Path(os.path.expanduser(re.sub(r"\\(.)", r"\1", word.strip("'\""))))
    if not path.is_absolute():
        if base is None:
            return None
        path = Path(base or ".") / path
    return str(path) if path.is_dir() else None


def git_commands(cmd: str, cwd: str):
    """Yield (command with git's global options removed, folder it acts on or None)."""
    # Decision: follow `cd` and `-C`, and report None for what can't be resolved ($VAR, $(…)) so the
    # caller asks. Rejected: assuming the session's folder, which skipped the gates.
    here: str | None = cwd
    for seg in segments(cmd):
        moved = re.match(rf"\(?\s*cd\s+({WORD})", seg)
        if moved:
            here = folder(moved.group(1), here)
            continue
        found = GIT_GLOBALS.search(seg)
        target = here
        for word in re.findall(rf"\s-C\s+({WORD})", found.group(0) if found else ""):
            target = folder(word, target)
        yield " ".join(without_git_globals(seg).split()), target


def names_land(words: list[str]) -> bool:
    """`af land`, a path to land, or the bare name where a program or an interpreter's script goes."""
    interpreted = bool(words) and Path(words[0]).name.startswith("python")
    return (any(w.endswith("/land") for w in words) or words[:1] == ["land"]
            or any(Path(w).name == "af" and words[i + 1:i + 2] == ["land"] for i, w in enumerate(words))
            or (interpreted and "land" in words))


def plain_dry_run(words: list[str]) -> bool:
    """`af land <KEY> --dry-run` exactly: no wrapper. A dry run closes nothing."""
    key = c.key_pattern()
    if words[:2] == ["af", "land"] or (words and sl.is_af(words[0]) and words[1:2] == ["land"]):
        words = ["bin/land", *words[2:]]
    return (bool(words) and words[0].endswith("bin/land") and "--dry-run" in words[1:]
            and sum(bool(re.fullmatch(key, w)) for w in words[1:]) == 1
            and all(re.fullmatch(rf"{key}|--dry-run", w) for w in words[1:]))


def closes_ticket(cmd: str) -> bool:
    """`ticket move <key> done` or `ticket close <key>`, in any form the shell guard can see."""
    pipelines = sl.parse(cmd)
    if pipelines is None:
        return bool(re.search(r"\bticket\b.*(\bmove\b.*\bdone\b|\bclose\b)", cmd))
    return any(any(w.endswith("ticket") for w in part.words)
               and ("move" in part.words and "done" in part.words or "close" in part.words)
               for p in pipelines for part in p)




def codex_gate(cmd: str) -> str:
    """For a Codex session: '' when the command is a gate spelled the way
    .codex/rules/agent-factory.rules matches it (so Codex asks the human), else how to spell it."""
    pipelines = sl.parse(cmd)
    alone = pipelines is not None and len(pipelines) == 1 and len(pipelines[0]) == 1
    part = pipelines[0][0] if alone else None
    # Codex matches rules only against plain commands: a redirect, heredoc or $variable makes it
    # check the whole `bash -lc` line, which no rule names, and the gate would not ask.
    plain = part is not None and not part.writes and not part.data and not any(part.dyn)
    words = part.words if plain else []
    if words[:2] == ["af", "land"]:
        return ""
    if words[:3] == ["af", "ticket", "close"]:
        return ""
    return ("On Codex, a command that closes a ticket must run on its own, spelled exactly "
            "`af land <KEY>` or `af ticket close <KEY> --sha <sha> --verify \"<cmd>\"` "
            "(not `ticket move … done`, not in a chain or wrapper), so Codex asks the human to approve it.")


def runs_land(cmd: str) -> bool:
    """True unless every mention of land only reads it or is a plain dry run."""
    # Decision: fail closed. Looking for the program name missed `timeout land …` and the like.
    pipelines = sl.parse(cmd)
    if pipelines is None:
        return "bin/land" in cmd or bool(re.search(r"\baf['\"]?\s+land\b", cmd))
    return any(any(names_land(part.words) for part in p)
               and not all(sl.is_read(part.words) or plain_dry_run(part.words) for part in p)
               for p in pipelines)


WRITERS = re.compile(r"\b(sed\s+-i|rm|mv|cp|tee|truncate|chmod|ln)\b|>")


def fake_af(cmd: str) -> str:
    """A command run as an `af` that is not agent-factory's (a file of that name in the repo), or ''."""
    # Decision: agent-factory runs as plain `af`, from PATH, which the launcher sets to this harness.
    # A path to some other af could be a copy in the repo that skips the gates. Rejected: trusting
    # any program named af.
    for pipeline in sl.parse(cmd) or []:
        for part in pipeline:
            for word in part.words[:2]:
                if Path(word).name == "af" and word != "af" and not sl.is_af(word):
                    return word
                if not (Path(word).name.startswith("python") or word in ("env", "exec", "command")):
                    break
    return ""


def protected_write(segment: str) -> str:
    """The protected glob a writing command names, or ''. Matches text: stops accidents, not intent."""
    globs = c.protected_globs()
    if not globs or not WRITERS.search(segment):
        return ""
    for glob in globs:
        stem = glob.split("*", 1)[0].rstrip("/")
        if stem and stem in segment:
            return glob
    return ""


def check_commit(cmd: str, cwd: str) -> None:
    # 1. secrets in what is staged
    scan = HARNESS / "bin" / "secret-scan"
    if scan.exists():
        r = subprocess.run([str(scan), "--staged"], cwd=cwd or None, capture_output=True, text=True)
        if r.returncode != 0:
            decide("deny", "Commit refused: staged changes contain a secret value.\n" + r.stdout.strip())
    # 2. provenance trailers (only for sessions launched by af agent)
    if not c.is_registered():
        return
    # 3. shared state (tickets, handoffs, worklog, registry) lives uncommitted in the main checkout
    #    and only the lead commits it. On an engineer's branch it collides with main at merge time.
    if c.identity()["role"] not in ("lead", "ops"):
        staged = c.git("diff", "--cached", "--name-only", cwd=cwd or None) or ""
        shared = [f for f in staged.splitlines() if f.startswith("agentops/")]
        if shared:
            decide("deny", "Commit refused: agentops/ is shared state that only the lead commits "
                   f"(staged: {', '.join(shared[:5])}). Unstage it: git restore --staged agentops/")
    msg = cmd
    m = re.search(r"(?:-F|--file)[ =](\S+)", cmd)
    if m:
        f = Path(m.group(1).strip("'\""))
        if not f.is_absolute():
            f = Path(cwd or ".") / f
        try:
            msg += "\n" + f.read_text()
        except OSError:
            pass
    need = {"Ticket": rf"Ticket:\s*{c.key_pattern()}", "Agent": r"Agent:\s*\S+", "Session": r"Session:\s*[0-9a-f-]{8,}"}
    missing = [k for k, pat in need.items() if not re.search(pat, msg)]
    if missing:
        ident = c.identity()
        decide("deny", "Commit refused: every commit needs trailers "
               f"(missing: {', '.join(missing)}). Add at the end of the message:\n"
               f"Ticket: {ident['ticket'] or c.ticket_prefix() + '-NNN'}\nAgent: {ident['name']}\nSession: <your session id>\n"
               "Your session id is in the banner at the start of this session.")


def main() -> None:
    load_helpers()
    data = json.load(sys.stdin)
    DATA.update(data)
    cmd = (data.get("tool_input") or {}).get("command", "")
    cwd = data.get("cwd") or ""
    if cwd and os.path.isdir(cwd):
        os.chdir(cwd)  # the repo (config, ticket prefix) is found from the session's folder
    if not cmd:
        return
    flat = " ".join(without_git_globals(cmd).split())

    # ---- secrets
    if re.search(r"(^|[\s/'\"=<])\.env(\s|$|['\";|&)])", cmd) and not re.search(r"\.env\.example", cmd):
        if not re.search(r"^\s*(git\s+(check-ignore|status|ls-files))", cmd):
            decide("deny", "Secrets: commands that touch .env are blocked for agent sessions "
                           "(they would put values in the transcript). Run it yourself, or have code "
                           "read the file at runtime.")
    if re.search(r"\b(printenv|env)\b\s*($|\|)", flat) or re.search(r"\bset\s*\|", flat):
        decide("deny", "Printing the whole environment can leak secrets into the transcript.")

    fake = fake_af(cmd)
    if fake:
        decide("deny", f"{fake} is not agent-factory. Run agent-factory as plain `af` (it is on your PATH).")

    reasons: list[str] = []  # every reason to ask, shown together
    unknown_commit = False
    for s, target in git_commands(cmd, cwd):
        # ---- staging by path
        if re.match(r"git\s+add\s+(.*\s)?(-A|--all|-u|--update|\.|\*|:/)(\s|$)", s):
            decide("deny", "Stage by path: `git add <path>…`, never -A / . / -u (CLAUDE.md rule 4).")
        if re.match(r"git\s+commit\b", s) and re.search(r"\s-[a-zA-Z]*a[a-zA-Z]*\b|\s--all\b", s):
            decide("deny", "No `git commit -a`: stage by path first (CLAUDE.md rule 4).")
        # ---- test evidence
        if re.search(TEST_RUNNERS, s) and re.search(r"\|\s*(tail|head)\b", s):
            decide("deny", "Never verify a suite through | tail or | head: the executed count must be "
                           "visible. Use af verify -- <command> (CLAUDE.md rule 5).")
        # ---- protected paths through the shell (accident catcher: the edit guard covers Edit/Write)
        touched = protected_write(s)
        if touched:
            decide("deny", f"{touched} is a protected path (agentops/config): never modified (CLAUDE.md rule 2).")
        # ---- force push
        if re.match(r"git\s+push\b", s) and re.search(r"\s(-f|--force|--force-with-lease)\b|\s\+\S", s):
            decide("deny", "Force push is not allowed.")
        # ---- commits
        if re.match(r"git\s+commit\b", s):
            check_commit(cmd, target or cwd)
            unknown_commit = unknown_commit or target is None
    if unknown_commit:
        decide("deny", "Can't tell which folder this commits in, so its staged changes can't be scanned. "
                       "Write the folder out instead of using a variable.")

    # ---- closing a ticket: the only ask
    # Decision: one approval per ticket. A real land run merges and closes the ticket, so it asks
    # once; a dry run does not. git merge, gh pr merge and pushes are left to the lead under CLAUDE.md.
    if runs_land(cmd):
        reasons.append("Approval gate: land merges this ticket into main and closes it.")
    if closes_ticket(cmd):
        reasons.append("Approval gate: this closes a ticket (moves it to done).")
    if reasons and codex():
        spelled = codex_gate(cmd)
        if spelled:
            decide("deny", " | ".join(dict.fromkeys(reasons)) + "\n" + spelled)
        return  # Codex's prompt rule asks the human; PermissionRequest marks the session waiting
    if reasons:
        mark_waiting(data, " | ".join(dict.fromkeys(reasons)))
        decide("ask", " | ".join(dict.fromkeys(reasons)))


if __name__ == "__main__":
    try:
        main()
    except Exception as error:  # SystemExit (decide) is not an Exception and passes through
        # Decision: fail closed. A crash exits 1, which Claude Code treats as "no opinion", so the
        # command would run unchecked. Rejected: letting the hook fail open. (On Codex, decide turns
        # the ask into a refusal.)
        decide("ask", f"The shell guard failed ({type(error).__name__}: {error}); asking instead of "
                      "letting this command run unchecked.")
