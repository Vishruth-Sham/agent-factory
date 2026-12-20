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



SHELLS = {"sh", "bash", "zsh", "dash", "ksh", "fish"}
INTERPRETERS = re.compile(r"^(python[0-9.]*|node|perl|ruby|osascript)$")
WRITER_PROGRAMS = {"rm", "mv", "cp", "tee", "truncate", "chmod", "chown", "ln", "install", "rsync", "dd",
                   "touch", "mkdir", "rmdir", "unlink", "shred"}
TMUX_READS = {"capture-pane", "capturep", "list-panes", "lsp", "list-windows", "lsw", "list-sessions", "ls",
              "display-message", "display", "show-options", "show", "has-session", "has", "list-clients",
              "lsc", "show-buffer", "showb", "list-buffers", "lsb", "-V"}
TMUX_FLAG_ARGS = {"-L", "-S", "-f", "-T"}
IDENTITY = r"(?:AGENT_[A-Z_]*|AGENTOPS_[A-Z_]*|TMUX_PANE|TMUX|AF_HOME|AF_HUMAN_TOKEN|AF_INSTALL_HOME)"


def strip_messages(cmd: str) -> str:
    """The command with commit/tag message text replaced by MSG, so words in a message are not
    read as commands or flags (`git commit -m "tidy -large files"` is not `commit -a`)."""
    out = sl.MESSAGE.sub('"MSG"', cmd)
    pattern = re.compile(rf"(\bgit\b[^;&|\n]*?\b(?:commit|tag|merge|stash|notes)\b[^;&|\n]*?\s)"
                         rf"(-[a-zA-Z]*m|--message)(=|\s+)(?!MSG\b){WORD}")
    for _ in range(20):
        new = pattern.sub(lambda m: f"{m.group(1)}{m.group(2)}{m.group(3)}MSG", out)
        if new == out:
            break
        out = new
    return out


def inner_commands(pipelines, depth: int = 0) -> list[str]:
    """Command strings run by a shell inside the command: `bash -c "…"`, `sh -lc '…'`, `eval …`."""
    found = []
    for pipeline in pipelines or []:
        for part in pipeline:
            words = part.words
            for i, w in enumerate(words):
                name = Path(w).name
                if name in SHELLS and i + 2 < len(words) + 1:
                    for j in range(i + 1, len(words) - 1):
                        if re.fullmatch(r"-[a-zA-Z]*c[a-zA-Z]*", words[j]):
                            found.append(words[j + 1])
                            break
                        if not words[j].startswith("-"):
                            break
                if w == "eval" and (i == 0 or words[i - 1] in ("command", "builtin", "exec")):
                    found.append(" ".join(words[i + 1:]))
    return found


def interpreter_code(pipelines) -> list[str]:
    """The code of interpreter one-liners: `python3 -c "…"`, `node -e "…"`, `perl -e …`."""
    code = []
    for pipeline in pipelines or []:
        for part in pipeline:
            words = part.words
            for i, w in enumerate(words[:-1]):
                if INTERPRETERS.match(Path(w).name):
                    for j in range(i + 1, len(words) - 1):
                        if re.fullmatch(r"-[a-zA-Z]*[ceE]", words[j]):
                            code.append(words[j + 1])
                            break
                    code += part.data  # a heredoc script: python3 - <<'EOF'
    return code


def gate_reasons(cmd: str, depth: int = 0) -> list[str]:
    """Why this command closes a ticket (land, ticket close/done), in any spelling the guard can see;
    [] when it does not. Fails closed: a spelling it can't follow that mentions the words asks."""
    reasons = []
    if runs_land(cmd):
        reasons.append("Approval gate: land merges this ticket into main and closes it.")
    if closes_ticket(cmd):
        reasons.append("Approval gate: this closes a ticket (moves it to done).")
    pipelines = sl.parse(cmd)
    mentions = bool(re.search(r"(?<![\w./-])land(?![\w-])|bin/land", cmd)) or (
        bool(re.search(r"\bticket\b", cmd)) and bool(re.search(r"\b(close|done)\b", cmd)))
    if depth < 3:
        for inner in inner_commands(pipelines):
            reasons += gate_reasons(inner, depth + 1)
    if mentions and not reasons:
        dynamic = pipelines is None or any(
            part.dyn[:1] == [True] or (part.words and sl.is_af(part.words[0]) and any(part.dyn[1:3]))
            for p in pipelines for part in p if part.words)
        wrapped = bool(inner_commands(pipelines)) or bool(interpreter_code(pipelines)) or bool(
            re.search(r"\b(eval|source|xargs)\b", cmd))
        if dynamic or wrapped:
            reasons.append("Approval gate: this may close a ticket (land, ticket close or done inside a "
                           "variable, eval, a nested shell or a script).")
    return reasons


def main_branch_reasons(cmd: str, cwd: str) -> list[str]:
    """Asks for anything that puts commits on the main branch without land: a push to main, a merge
    while on main, gh pr merge."""
    main = c.config().get("main_branch") or "main"
    reasons = []
    for s, target in git_commands(cmd, cwd):
        try:
            words = shlex.split(s)
        except ValueError:
            words = s.split()
        if words[:2] == ["git", "push"]:
            opts = [w for w in words[2:] if w.startswith("-")]
            refs = [w for w in words[2:] if not w.startswith("-")][1:]
            dsts = [r.lstrip("+").split(":")[-1].removeprefix("refs/heads/") for r in refs]
            if main in dsts and any(o in ("-d", "--delete") for o in opts) or f":{main}" in refs:
                decide("deny", f"Deleting {main} on the remote is not allowed.")
            if main in dsts or any(o in ("--all", "--mirror") for o in opts):
                reasons.append(f"Approval gate: this pushes to {main} without land.")
            elif not refs:
                branch = c.git("rev-parse", "--abbrev-ref", "HEAD", cwd=target) if target else None
                if branch is None or branch == main:
                    reasons.append(f"Approval gate: this pushes {main} (or a branch that can't be told) without land.")
        elif words[:2] == ["git", "merge"] and not any(w in ("--abort", "--quit") for w in words):
            branch = c.git("rev-parse", "--abbrev-ref", "HEAD", cwd=target) if target else None
            if branch is None or branch == main:
                reasons.append(f"Approval gate: this merges into {main} without land.")
    if re.search(r"\bgh\s+pr\s+merge\b", cmd) or re.search(r"\bgh\s+api\b.*/merges?\b", cmd):
        reasons.append(f"Approval gate: this merges a pull request into {main} without land.")
    return reasons


def tmux_problem(cmd: str) -> str:
    """'' unless the command drives tmux beyond reading: typing into panes, new windows, options."""
    # Decision: agents may read tmux (capture-pane, list-*), never type into it. Rejected: no rule,
    # which let an agent press the human's key in another agent's prompt with send-keys.
    for m in re.finditer(r"(?<![\w-])tmux(?![\w-])", cmd):
        rest = cmd[m.end():]
        rest = re.split(r"(?<!\\)[;&|\n]|&&|\|\|", rest, maxsplit=1)[0]
        if "\\;" in cmd[m.end():] or re.search(r"\s-C+\b", rest):
            return "tmux command chains and control mode"
        try:
            words = shlex.split(rest)
        except ValueError:
            return "a tmux command it can't read"
        i = 0
        while i < len(words) and words[i].startswith("-") and words[i] != "-V":
            i += 2 if words[i] in TMUX_FLAG_ARGS else 1
        sub = words[i] if i < len(words) else "new-session"
        if sub not in TMUX_READS:
            return f"tmux {sub}"
    return ""


def identity_problem(bare: str) -> str:
    if re.search(rf"(^|[\s;&|(`'\"])(?:export\s+|readonly\s+|declare\s+(?:-\S+\s+)*|typeset\s+(?:-\S+\s+)*)?{IDENTITY}=", bare):
        return "setting an agent identity variable"
    if re.search(rf"\bunset\b[^;&|\n]*\b{IDENTITY}\b", bare):
        return "unsetting an agent identity variable"
    if re.search(rf"\benv\b[^;&|\n]*\s(?:-u\s*|--unset[=\s]){IDENTITY}\b", bare):
        return "env -u on an agent identity variable"
    if re.search(r"\benv\b(\s+-\S+)*\s+(-i|--ignore-environment|-)(\s|$)", bare):
        return "env -i (a clean environment drops the agent's identity)"
    return ""


def guarded_paths() -> list[str]:
    """Path fragments no shell command of an agent session may write."""
    home = str(c.af_home())
    frags = [".agent-factory", home, "$AF_HOME", "${AF_HOME", "AF_INSTALL_HOME", "claude-archive"]
    if c.identity()["role"] != "ops":
        frags += [p.rstrip("/") for p in c.SETTINGS_PATHS]
    for glob in c.protected_globs():
        stem = glob.split("*", 1)[0].rstrip("/")
        if stem:
            frags.append(stem)
    return [f for f in frags if f]


def write_problem(bare: str) -> str:
    """The guarded path a shell command writes, or ''. Reads stay allowed."""
    frags = guarded_paths()
    pipelines = sl.parse(bare)
    if pipelines is None:  # can't follow it: match the text, as before
        if WRITERS.search(bare) or re.search(r"\b(python[0-9.]*|node|perl|ruby)\b", bare):
            return next((f for f in frags if f in bare), "")
        return ""
    for pipeline in pipelines:
        for part in pipeline:
            targets = list(part.writes)
            words = part.words
            if words:
                name = Path(words[0]).name
                if name in WRITER_PROGRAMS or (name == "sed" and any(w.startswith("-i") for w in words[1:])) \
                        or (name == "perl" and any(re.fullmatch(r"-[a-zA-Z]*i\S*", w) for w in words[1:])) \
                        or (name == "git" and words[1:2] in (["mv"], ["rm"], ["checkout"], ["restore"])):
                    targets += words[1:]
            for t in targets:
                hit = next((f for f in frags if f in t), "")
                if hit:
                    return hit
    for code in interpreter_code(pipelines):
        if re.search(r"open\(|write|unlink|remove|rename|rmtree|replace|copy|move|>|writeFile|truncate", code):
            hit = next((f for f in frags if f in code), "")
            if hit:
                return hit
    return ""


def commit_all(s: str) -> bool:
    """`git commit -a` / `--all` / `-am …`, read as flags, not text inside a message."""
    try:
        words = shlex.split(s)
    except ValueError:
        words = s.split()
    i = words.index("commit") + 1 if "commit" in words else len(words)
    while i < len(words):
        w = words[i]
        if w in ("-m", "-F", "--message", "--file", "-c", "-C", "--author", "--date", "--fixup", "--squash",
                 "--trailer", "-t", "--template"):
            i += 2
            continue
        if w == "--all":
            return True
        if w == "--":
            break
        if w.startswith("-") and not w.startswith("--"):
            letters = w[1:]
            for ch in letters:
                if ch == "a":
                    return True
                if ch in "mFcCt":
                    break
        i += 1
    return False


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
    if re.search(r"--amend\b", cmd) and (re.search(r"--no-edit\b", cmd) or not re.search(r"\s(-m|-F|--message|--file)\b", cmd)):
        msg += "\n" + (c.git("log", "-1", "--format=%B", cwd=cwd or None) or "")  # the message it keeps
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
    bare = strip_messages(cmd)  # message text is not commands or flags
    flat = " ".join(without_git_globals(bare).split())

    # ---- secrets: every .env* file except .env.example, and the human token
    for m in re.finditer(r"(^|[\s/'\"=<(,])\.env([\w.*-]*)", bare):
        if m.group(2) != ".example" and not re.search(r"^\s*(git\s+(check-ignore|status|ls-files))", bare):
            decide("deny", "Secrets: commands that touch .env files are blocked for agent sessions "
                           "(they would put values in the transcript). Run it yourself, or have code "
                           "read the file at runtime.")
    if re.search(r"human-token|AF_HUMAN_TOKEN", bare):
        decide("deny", "The human token is for the Mac app only; agent sessions never read it.")
    if re.search(r"\b(printenv|env)\b\s*($|\|)", flat) or re.search(r"\bset\s*\|", flat):
        decide("deny", "Printing the whole environment can leak secrets into the transcript.")

    # ---- identity and the human's controls
    who = identity_problem(bare)
    if who:
        decide("deny", f"Sessions can't change who they are ({who}). Your identity comes from af agent.")
    if re.search(r"(?<![\w-])answer(?![\w-])", bare) and re.search(r"(?<![\w-])af(?![\w-])|bin/answer", bare):
        decide("deny", "Only the human answers approval prompts (af answer is for the Mac app and the "
                       "human's own terminal).")
    driving = tmux_problem(bare)
    if driving:
        decide("deny", f"Agent sessions may read tmux, not drive it ({driving}). To reach another "
                       "session use af msg; to start one, af agent start.")

    fake = fake_af(cmd)
    if fake:
        decide("deny", f"{fake} is not agent-factory. Run agent-factory as plain `af` (it is on your PATH).")

    # ---- protected paths, team settings and agent-factory itself, through the shell
    touched = write_problem(bare)
    if touched:
        decide("deny", f"{touched} is protected (protected globs, the team's settings in agentops/, or "
                       "agent-factory itself): agent sessions never change it from the shell (rules.md rule 2).")

    reasons: list[str] = []  # every reason to ask, shown together
    unknown_commit = False
    for s, target in git_commands(bare, cwd):
        # ---- staging by path
        if re.match(r"git\s+add\s+(.*\s)?(-A|--all|-u|--update|\./?|\*|:/)(\s|$)", s):
            decide("deny", "Stage by path: `git add <path>…`, never -A / . / -u (rules.md rule 4).")
        if re.match(r"git\s+commit\b", s) and commit_all(s):
            decide("deny", "No `git commit -a`: stage by path first (rules.md rule 4).")
        # ---- test evidence
        if re.search(TEST_RUNNERS, s) and re.search(r"\|\s*(tail|head)\b", s):
            decide("deny", "Never verify a suite through | tail or | head: the executed count must be "
                           "visible. Use af verify -- <command> (rules.md rule 5).")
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

    # ---- closing a ticket, and putting commits on main some other way
    # Decision: one approval per ticket. A real land run merges and closes the ticket, so it asks
    # once; a dry run does not. Other ways onto main (a push to main, a merge on main, gh pr merge)
    # ask too, so land's prompt can't be skipped by pushing first.
    gates = gate_reasons(bare)
    reasons += gates
    reasons += main_branch_reasons(bare, cwd)
    if gates and codex():
        spelled = codex_gate(cmd)
        if spelled:
            decide("deny", " | ".join(dict.fromkeys(reasons)) + "\n" + spelled)
        if len(reasons) == len(gates):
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
