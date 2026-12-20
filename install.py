#!/usr/bin/env python3
"""Install or update agent-factory in ~/.agent-factory (the Mac app runs this at every launch).

  ./install.py [--home DIR] [--link-bin DIR] [--quiet]
  ./install.py <repo> [--prefix KEY] [--protected "glob …"] [--tmux-session NAME]
                                      install, then `af init <repo>`

Layout of the home folder:
  versions/<version>-<hash>/   one folder per installed version: bin/ (af and its commands), hooks/,
                               lib/, agents/ and skills/ (a Claude Code plugin), settings.json, rules.md
  current -> versions/…        the version every session is launched with; an update swaps it, so the
                               next hook call of a running session already uses the new code
  human-token                  a secret only the Mac app reads (mode 600): proves a button press
                               was the human's (`af answer`); agent sessions can't read it
  bin/af -> ../current/bin/af  put ~/.agent-factory/bin on your PATH (or use --link-bin /usr/local/bin)

Nothing goes into any repo. Standard library only (Python 3.10+).
"""
from __future__ import annotations

import argparse
import hashlib
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SOURCE = HERE / "harness"
KEEP = 3  # versions kept in versions/: the current one and the two before it


def files(root: Path) -> list[Path]:
    return [p for p in sorted(root.rglob("*"))
            if p.is_file() and "__pycache__" not in p.parts and p.suffix != ".pyc" and p.name != ".DS_Store"]


def version_id(source: Path) -> str:
    digest = hashlib.sha256()
    for path in files(source):
        digest.update(path.relative_to(source).as_posix().encode() + b"\0" + path.read_bytes() + b"\0")
    version = (source / "VERSION").read_text().strip()
    return f"{version}-{digest.hexdigest()[:10]}"


def install(home: Path, source: Path = SOURCE) -> tuple[Path, bool]:
    """Copy `source` into home/versions/<id> (once) and point home/current at it. Returns the version
    folder and whether `current` changed."""
    vid = version_id(source)
    versions = home / "versions"
    dest = versions / vid
    if not dest.exists():
        versions.mkdir(parents=True, exist_ok=True)
        tmp = versions / f".{vid}.tmp-{os.getpid()}"
        shutil.rmtree(tmp, ignore_errors=True)
        for path in files(source):
            out = tmp / path.relative_to(source)
            out.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, out)
        for path in (tmp / "bin").iterdir():
            path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        tmp.replace(dest)  # appears whole or not at all
    current = home / "current"
    target = Path("versions") / vid
    changed = not current.is_symlink() or Path(os.readlink(current)) != target
    if changed:
        # Decision: swap a symlink with rename, which is atomic, so a hook that runs mid-update sees
        # the old version or the new one, never half of each.
        link = home / f".current.tmp-{os.getpid()}"
        if link.is_symlink() or link.exists():
            link.unlink()
        link.symlink_to(target, target_is_directory=True)
        link.replace(current)
    bin_dir = home / "bin"
    bin_dir.mkdir(exist_ok=True)
    af = bin_dir / "af"
    if not af.is_symlink():
        if af.exists():
            af.unlink()
        af.symlink_to(Path("..") / "current" / "bin" / "af")
    prune(versions, keep={vid})
    make_token(home)
    return dest, changed


def make_token(home: Path) -> None:
    """home/human-token (mode 600): the Mac app passes it to `af answer` to show the human pressed
    the button. Agent sessions are refused reads of it by the guards."""
    path = home / "human-token"
    if path.exists():
        return
    import secrets
    try:
        fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        return
    with os.fdopen(fd, "w") as f:
        f.write(secrets.token_hex(24) + "\n")


def prune(versions: Path, keep: set[str]) -> None:
    """Keep the newest KEEP versions (and `keep`); remove older ones and leftovers of failed copies."""
    entries = sorted((p for p in versions.iterdir() if p.is_dir()), key=lambda p: p.stat().st_mtime, reverse=True)
    for i, path in enumerate(entries):
        if path.name.startswith(".") or (i >= KEEP and path.name not in keep):
            shutil.rmtree(path, ignore_errors=True)


def link_bin(home: Path, folder: Path) -> str:
    link = folder / "af"
    if link.is_symlink() or not link.exists():
        if link.is_symlink():
            link.unlink()
        link.symlink_to(home / "bin" / "af")
        return f"linked {link} -> {home / 'bin' / 'af'}"
    return f"not linked: {link} exists and is not a link"


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("repo", nargs="?", help="also set this git repository up (af init)")
    p.add_argument("--home", default=os.environ.get("AF_INSTALL_HOME") or "~/.agent-factory",
                   help="where to install (default ~/.agent-factory)")
    p.add_argument("--link-bin", help="also put an `af` link in this folder, e.g. /usr/local/bin")
    p.add_argument("--quiet", action="store_true", help="print only errors and the installed folder")
    p.add_argument("--prefix"); p.add_argument("--protected"); p.add_argument("--tmux-session")
    a = p.parse_args()
    home = Path(a.home).expanduser().resolve()
    dest, changed = install(home)
    if a.quiet:
        print(dest)
    else:
        print(f"agent-factory {dest.name} {'installed' if changed else 'already installed'} in {home}")
    if a.link_bin:
        print(link_bin(home, Path(a.link_bin).expanduser()))
    on_path = any(Path(d).expanduser() in (home / "bin", Path(a.link_bin or "/nonexistent").expanduser())
                  for d in os.environ.get("PATH", "").split(os.pathsep) if d)
    if not a.quiet and not on_path and not shutil.which("af"):
        print(f"\nAdd it to your PATH:  echo 'export PATH=\"{home / 'bin'}:$PATH\"' >> ~/.zshrc")
    if a.repo:
        args = [sys.executable, str(home / "current" / "bin" / "init"), a.repo]
        for flag in ("prefix", "protected", "tmux_session"):
            if getattr(a, flag) is not None:
                args += [f"--{flag.replace('_', '-')}", getattr(a, flag)]
        return subprocess.run(args).returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
