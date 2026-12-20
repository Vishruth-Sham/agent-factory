#!/usr/bin/env python3
"""Regenerate harness/lib/known_files.tsv: the sha256 of every code file an install from before the
code moved out (template/, up to 2.0) could have put in a repo. `af migrate` removes a file only
when it matches one of these, so files a team edited are kept.

  tools/known_files.py        (run from the agent-factory checkout; reads git history)
"""
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "harness" / "lib"))
import repo_setup as rs  # noqa: E402


def git(*args: str, text: bool = True):
    return subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=text, check=True).stdout


def is_code(rel: str) -> bool:
    return rel.startswith(rs.OLD_CODE_DIRS) or rel in rs.OLD_CODE_FILES or rel == rs.OLD_RULES


def main() -> None:
    rows = set()
    for commit in git("log", "--format=%H", "--", "template").split():
        for line in git("ls-tree", "-r", commit, "--", "template").splitlines():
            meta, path = line.split("\t", 1)
            rel = path[len("template/"):]
            if meta.split()[1] != "blob" or not is_code(rel):
                continue
            data = git("cat-file", "blob", meta.split()[2], text=False)
            digest = rs.sha(rs.without_project(data.decode())) if rel == rs.OLD_RULES else rs.sha(data)
            rows.add((digest, rel))
    out = ["# sha256\tpath: code files of installs before 2.0 (tools/known_files.py writes this)"]
    out += [f"{d}\t{p}" for d, p in sorted(rows, key=lambda r: (r[1], r[0]))]
    rs.KNOWN.write_text("\n".join(out) + "\n")
    print(f"{len(rows)} entries -> {rs.KNOWN}")


if __name__ == "__main__":
    main()
