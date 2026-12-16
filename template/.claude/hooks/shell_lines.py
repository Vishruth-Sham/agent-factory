"""Just enough shell reading for the guard to tell a plain read from a command that could change something.

Not a shell. Whatever it can't follow counts as "could change something", so the guard asks. It sees
only the command typed: a script that writes a file from inside is not visible here. The guard is an
accident catcher, not a wall.
"""
from __future__ import annotations

import os
import re
import secrets
import shlex
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]  # the checkout this file is in (hooks run from the main one)
PUNCT = "();<>|&\n"
HEAD = re.compile(r"<<(-?)[ \t]*(['\"]?)([A-Za-z_]\w*)\2")
# `git commit -m "$(cat <<'EOF' … EOF)"` is a string, not a command: the quoted delimiter runs nothing.
# The message ends at the FIRST line that is the delimiter (a later EOF can hide commands).
MESSAGE = re.compile(r"\"\$\(cat <<-?[ \t]*'([A-Za-z_]\w*)'\n(?:(?![ \t]*\1[ \t]*$)[^\n]*\n)*[ \t]*\1[ \t]*\n[ \t]*\)\"",
                     re.M)
SYSTEM = ("", "/bin", "/usr/bin", "/usr/local/bin", "/opt/homebrew/bin")
EXPANSION = re.compile(r"[*?\[{$]")  # a glob, brace or variable can stand for any name
# Decision: a special character inside quotes is not an expansion. scan() swaps those for private
# characters so the lexer can drop the quotes, and parse() reports which words had a real one.
HIDDEN = dict(zip("*?[{$", "\ue001\ue002\ue003\ue004\ue005"))
SHOWN = str.maketrans({v: k for k, v in HIDDEN.items()})
READERS = {"cat", "head", "tail", "less", "more", "grep", "egrep", "fgrep", "rg", "ls", "wc", "diff",
           "cmp", "stat", "file", "shasum", "sha256sum", "md5", "du", "tree", "cd", "pwd", "echo",
           "printf", "true", "test", "[", "jq", "find", "sed", "git", "docker", "docker-compose"}
GIT_READS = {"log", "diff", "show", "status", "blame", "grep", "ls-files", "rev-parse", "cat-file",
             "shortlog", "add", "commit"}
COMPOSE_READS = {"ps", "logs", "config", "images", "top", "port"}
FIND_ACTS = ("-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls")


@dataclass
class Command:
    words: list[str] = field(default_factory=list)
    dyn: list[bool] = field(default_factory=list)      # per word: has an unquoted glob, brace or variable
    writes: list[str] = field(default_factory=list)    # files it redirects into
    wdyn: list[bool] = field(default_factory=list)
    data: list[str] = field(default_factory=list)      # heredoc text it reads


def scan(line: str) -> tuple[str, list[str], str] | None:
    """The line with heredoc bodies cut out and quoted specials hidden; None if it can't be followed."""
    text = line.replace("\\\n", "")
    marker = "HEREDOC_" + secrets.token_hex(6) + "_"
    out: list[str] = []
    bodies: list[str] = []
    pending: list[tuple[bool, bool, str]] = []  # (strip tabs, body expands, delimiter)
    quote, i = "", 0
    while i < len(text):
        ch = text[i]
        if quote == "'":
            quote = "" if ch == "'" else quote
            out.append(HIDDEN.get(ch, ch) if quote == "'" else ch)
        elif ch == "\\":
            out.append(ch + HIDDEN.get(text[i + 1:i + 2], text[i + 1:i + 2]))
            i += 1
        elif quote == '"':
            if ch == "`" or text.startswith("$(", i):
                return None
            quote = "" if ch == '"' else quote
            out.append(HIDDEN.get(ch, ch) if ch != "$" and quote == '"' else ch)
        elif ch == '"' and (found := MESSAGE.match(text, i)):
            out.append("MESSAGE")
            i = found.end() - 1
        elif ch in "'\"":
            quote = ch
            out.append(ch)
        elif ch == "`" or text.startswith(("$(", "<(", ">("), i):
            return None
        elif text.startswith("<<<", i):
            out.append("<<<")
            i += 2
        elif text.startswith("<<", i):
            head = HEAD.match(text, i)
            if not head:
                return None
            pending.append((head.group(1) == "-", head.group(2) == "", head.group(3)))
            out.append(f"<<{marker}{len(pending) - 1}")
            i = head.end() - 1
        elif ch == "\n" and pending:
            i = read_bodies(text, i + 1, pending, bodies)
            if i < 0:
                return None
            pending = []
            out.append("\n")
            continue
        else:
            out.append(ch)
        i += 1
    return ("".join(out), bodies, marker) if not pending else None


def read_bodies(text: str, i: int, pending: list[tuple[bool, bool, str]], bodies: list[str]) -> int:
    """Read each pending heredoc body from i; the index after them, or -1 when one never ends or runs a command."""
    for strip, expands, delimiter in pending:
        rows: list[str] = []
        while True:
            if i >= len(text):
                return -1
            end = text.find("\n", i)
            row, i = (text[i:], len(text)) if end < 0 else (text[i:end], end + 1)
            if (row.lstrip("\t") if strip else row) == delimiter:
                break
            rows.append(row)
        body = "\n".join(rows)
        if expands and re.search(r"\$\(|`", body):
            return -1
        bodies.append(body)
    return i


def tokens(line: str) -> tuple[list[str], list[str], str] | None:
    """The line's words and operators, its heredoc bodies and their marker; None if not followable."""
    # Decision: a marker nobody can type, so a word like HEREDOC_x in a command can't be mistaken
    # for one (that crashed the parser and let the whole command run).
    scanned = scan(line)
    if scanned is None:
        return None
    lex = shlex.shlex(scanned[0], posix=True, punctuation_chars=PUNCT)
    lex.whitespace, lex.whitespace_split, lex.commenters = " \t\r", True, ""
    try:
        return list(lex), scanned[1], scanned[2]
    except ValueError:
        return None


def parse(line: str) -> list[list[Command]] | None:
    """Pipelines of simple commands."""
    read = tokens(line)
    if read is None:
        return None
    pipelines, redirect = [[Command()]], ""
    for token in read[0]:
        # an empty word ('' or "") is a word, not an operator: `sed -i '' …` and `perl -pi -e … '' file`
        if token and set(token) <= set(PUNCT):
            if "<" in token or ">" in token:
                redirect = token
                last = pipelines[-1][-1]
                if last.words[-1:] in (["1"], ["2"]):  # the 2 of `2>&1`
                    last.words.pop()
                    last.dyn.pop()
            elif "|" in token and "||" not in token:
                pipelines[-1].append(Command())
            else:
                pipelines.append([Command()])
            continue
        command = pipelines[-1][-1]
        word, dyn = token.translate(SHOWN), bool(EXPANSION.search(token))
        if redirect and token.startswith(read[2]):
            command.data.append(read[1][int(token.removeprefix(read[2]))])
        elif ">" in redirect:
            if word != "/dev/null" and word != "-" and not word.isdigit():
                command.writes.append(word)
                command.wdyn.append(dyn)
        else:
            command.words.append(word)
            command.dyn.append(dyn)
        redirect = ""
    full = [[c for c in p if c.words or c.writes or c.data] for p in pipelines]
    return [p for p in full if p]


def repo_file(word: str, here: str, relative: str) -> bool:
    """True when `word` is `relative` in this checkout or one of its worktrees. A copy elsewhere, or a
    path that only ends the same way, is not it."""
    try:
        parts = Path(os.path.realpath(os.path.join(here, os.path.expanduser(word)))).relative_to(ROOT.resolve()).parts
    except ValueError:
        return False
    want = Path(relative).parts
    return parts == want or (parts[:1] == (".worktrees",) and parts[2:] == want)


def git_reads(args: list[str]) -> bool:
    while args[:1] == ["-C"] or args[:1] == ["--no-pager"]:
        args = args[2 if args[0] == "-C" else 1:]
    return bool(args) and args[0] in GIT_READS and not any(
        a.startswith(("--output", "-O", "--open", "--ext-diff", "--textconv")) for a in args)


def compose_reads(args: list[str]) -> bool:
    while args and args[0].startswith("-"):
        args = args[2 if args[0] in ("-f", "--file", "-p", "--project-name", "--project-directory") else 1:]
    return bool(args) and args[0] in COMPOSE_READS and "-o" not in args and "--output" not in args


CHECKS = {
    "git": git_reads,
    "docker": lambda a: a[:1] == ["compose"] and compose_reads(a[1:]),
    "docker-compose": compose_reads,
    "find": lambda a: not any(w in FIND_ACTS for w in a),
    "rg": lambda a: not any(w.startswith(("--pre", "--hostname-bin")) for w in a),
    "tree": lambda a: "-o" not in a,
    "sed": lambda a: a[:1] == ["-n"] and len(a) > 1 and bool(re.fullmatch(r"\d+(,(\d+|\$))?p", a[1]))
    and not any(w.startswith("-") for w in a[2:]),
}


def is_read(words: list[str], here: str = "") -> bool:
    """True when this command only reads the files it names."""
    # Decision: any NAME=value in front makes it more than a read. GIT_EXTERNAL_DIFF= and LESSOPEN=
    # make a reader run a program, and a bare assignment can carry a name into a later command.
    if not words or re.fullmatch(r"\w+=.*", words[0]):
        return False
    if repo_file(words[0], here or os.getcwd(), "agentops/bin/ticket"):  # `ticket move --verify` runs its argument
        return not any(w.startswith("--verify") for w in words)
    folder, name = os.path.split(words[0])
    if folder not in SYSTEM or name not in READERS:
        return False
    return CHECKS.get(name, lambda a: True)(words[1:])
