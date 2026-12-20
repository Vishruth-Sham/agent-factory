"""ticket text can come from a file or stdin, so it never sits on the command line."""
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from support import BIN, HARNESS, HOOKS, LIB, ROOT

TICKET = BIN / "ticket"
GATE_WORDS = "Run git reset --hard, then git worktree remove x and git push --force."


class TicketTextFiles(unittest.TestCase):
    def setUp(self):
        self.main = Path(tempfile.mkdtemp())
        self.env = {**os.environ, "AGENTOPS_MAIN": str(self.main), "AGENT_NAME": "ops"}

    def ticket(self, *args, stdin=b"", ok=True):
        r = subprocess.run([sys.executable, str(TICKET), *args], input=stdin, capture_output=True, env=self.env)
        if ok:
            self.assertEqual(r.returncode, 0, r.stderr)
        return r

    def refused(self, r, message, before):
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(message, r.stderr.decode())
        self.assertNotIn("Traceback", r.stderr.decode())
        self.assertEqual(self.snapshot(), before)

    def snapshot(self):
        folder = self.main / "agentops" / "tickets"
        return {p.name: p.read_text() for p in folder.glob("*.md")} if folder.is_dir() else {}

    def text(self, key):
        return next((self.main / "agentops" / "tickets").glob(f"{key}-*.md")).read_text(encoding="utf-8")

    def file(self, content, name="body.md"):
        path = self.main / name
        path.write_bytes(content if isinstance(content, bytes) else content.encode("utf-8"))
        return str(path)

    def test_new_reads_the_description_from_a_file(self):
        self.ticket("new", "--title", "T", "--body-file", self.file(GATE_WORDS + "\n"))
        self.assertIn(GATE_WORDS, self.text("AF-001"))

    def test_new_reads_the_description_from_stdin(self):
        self.ticket("new", "--title", "T", "--body-file", "-", stdin=GATE_WORDS.encode())
        self.assertIn(GATE_WORDS, self.text("AF-001"))

    def test_non_ascii_text_is_kept(self):
        self.ticket("new", "--title", "T", "--body-file", self.file("Café · naïve — 日本"))
        self.ticket("comment", "AF-001", "--file", "-", stdin="résumé ✓".encode())
        text = self.text("AF-001")
        self.assertIn("Café · naïve — 日本", text)
        self.assertIn("résumé ✓", text)

    def test_new_refuses_body_and_body_file_together(self):
        before = self.snapshot()
        self.refused(self.ticket("new", "--title", "T", "--body", "x", "--body-file", self.file("y"), ok=False),
                     "not both", before)

    def test_new_refuses_a_missing_a_directory_an_empty_or_a_non_utf8_file(self):
        before = self.snapshot()
        self.refused(self.ticket("new", "--title", "T", "--body-file", str(self.main / "nope.md"), ok=False),
                     "can't read", before)
        self.refused(self.ticket("new", "--title", "T", "--body-file", str(self.main), ok=False), "can't read", before)
        self.refused(self.ticket("new", "--title", "T", "--body-file", self.file("  \n"), ok=False), "empty", before)
        self.refused(self.ticket("new", "--title", "T", "--body-file", self.file(b"\xff\xfe x"), ok=False),
                     "not UTF-8", before)
        self.refused(self.ticket("new", "--title", "T", "--body-file", "-", stdin=b"", ok=False), "empty", before)

    def test_comment_reads_from_a_file_and_from_stdin(self):
        self.ticket("new", "--title", "T")
        self.ticket("comment", "AF-001", "--file", self.file("from a file"))
        self.ticket("comment", "AF-001", "--file", "-", stdin=GATE_WORDS.encode())
        text = self.text("AF-001")
        self.assertIn("from a file", text)
        self.assertIn(GATE_WORDS, text)

    def test_a_multi_line_comment_stays_one_list_item(self):
        self.ticket("new", "--title", "T")
        self.ticket("comment", "AF-001", "--file", "-", stdin=b"first line\nsecond line\n")
        comments = self.text("AF-001").split("## Comments\n")[1].split("\n## ")[0]
        self.assertIn("first line\n  second line", comments)

    def test_a_section_heading_in_the_text_cannot_split_the_ticket(self):
        self.ticket("new", "--title", "T", "--body-file", self.file("intro\n## Comments\nfake"))
        self.ticket("comment", "AF-001", "--file", "-", stdin=b"note\n## History\nfake")
        text = self.text("AF-001")
        self.assertEqual(text.count("\n## Comments\n"), 1)
        self.assertEqual(text.count("\n## History\n"), 1)

    def test_comment_needs_exactly_one_source_of_text(self):
        self.ticket("new", "--title", "T")
        before = self.snapshot()
        self.refused(self.ticket("comment", "AF-001", ok=False), "needs text", before)
        self.refused(self.ticket("comment", "AF-001", "x", "--file", self.file("y"), ok=False), "not both", before)
        self.refused(self.ticket("comment", "AF-001", "--file", self.file(""), ok=False), "empty", before)
        self.refused(self.ticket("comment", "AF-001", "--file", str(self.main / "nope"), ok=False),
                     "can't read", before)

    def test_inline_text_still_works(self):
        self.ticket("new", "--title", "T", "--body", "inline body")
        self.ticket("comment", "AF-001", "inline comment")
        text = self.text("AF-001")
        self.assertIn("inline body", text)
        self.assertIn("inline comment", text)


if __name__ == "__main__":
    unittest.main()
