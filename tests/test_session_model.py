"""the dashboard shows the model in use, and resume follows roles.tsv."""
import json
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

from support import ROOT
BIN = ROOT / "agentops" / "bin"


def load(name):
    loader = SourceFileLoader(f"bin_{name}", str(BIN / name))
    module = module_from_spec(spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


status, agent = load("status"), load("agent")


def reply(model, sidechain=False):
    return json.dumps({"type": "assistant", "isSidechain": sidechain, "message": {"model": model}})


def transcript(*lines):
    f = Path(tempfile.mkdtemp()) / "t.jsonl"
    f.write_text("\n".join(lines) + "\n")
    return str(f)


class LiveModel(unittest.TestCase):
    def test_latest_reply_wins(self):
        t = transcript(reply("claude-sonnet-5-5"), reply("claude-opus-5-5"))
        self.assertEqual(status.live_model(t), "opus")

    def test_subagent_synthetic_and_broken_lines_ignored(self):
        t = transcript(reply("claude-opus-5-5"), reply("claude-haiku-4-5", sidechain=True),
                       reply("<synthetic>"), "{half-written")
        self.assertEqual(status.live_model(t), "opus")

    def test_missing_transcript_gives_nothing(self):
        self.assertEqual(status.live_model("/nonexistent/t.jsonl"), "")
        self.assertEqual(status.live_model(""), "")

    def test_reply_further_back_than_one_chunk_is_found(self):
        big = json.dumps({"type": "user", "text": "x" * (status.TAIL_BYTES * 2)})
        t = transcript(reply("claude-sonnet-5-5"), reply("claude-opus-5-5"), big)
        self.assertEqual(status.live_model(t), "opus")


class Snapshot(unittest.TestCase):
    """The ticket's bug: the dashboard row itself, not just the reader."""

    def row_for(self, transcript_path):
        row = {"session_id": "s1", "name": "lead", "role": "lead", "model": "sonnet",
               "effort": "high", "started_at": "", "transcript_path": transcript_path}
        with mock.patch.object(status.c, "read_registry", return_value=[row]), \
             mock.patch.object(status.c, "all_states", return_value=[]), \
             mock.patch.object(status.c, "all_tickets", return_value=[]), \
             mock.patch.object(status.c, "state_dir", return_value=Path(tempfile.mkdtemp())):
            return next(line for line in status.snapshot().splitlines() if line.startswith("lead"))

    def test_shows_model_in_use(self):
        self.assertIn("opus·high", self.row_for(transcript(reply("claude-opus-5-5"))))

    def test_falls_back_to_launch_model(self):
        for path in ("", "/nonexistent/t.jsonl"):
            self.assertIn("sonnet·high", self.row_for(path))


class RolesFile(unittest.TestCase):
    def test_lead_is_opus_medium(self):
        # This checkout's roles.tsv, not the main checkout's.
        with mock.patch.object(agent.c, "main_root", return_value=ROOT):
            lead = agent.roles()["lead"]
        self.assertEqual((lead["model"], lead["effort"]), ("opus", "medium"))

    def test_every_row_has_well_formed_columns(self):
        # A missing space once merged two columns into the effort "highno".
        lines = (ROOT / "agentops" / "roles.tsv").read_text().splitlines()
        rows = [line.split() for line in lines if line.strip() and not line.startswith("#")]
        for role, model, effort, worktree, *_ in rows:
            self.assertIn(model, {"sonnet", "opus", "haiku"}, role)
            self.assertIn(effort, {"low", "medium", "high", "xhigh", "max"}, role)
            self.assertIn(worktree, {"yes", "no"}, role)


class ResumeSettings(unittest.TestCase):
    ROW = {"model": "sonnet", "effort": "high"}

    def test_lead_follows_roles_file(self):
        conf = {"model": "opus", "effort": "medium"}
        self.assertEqual(agent.resume_settings("lead", self.ROW, conf), ("opus", "medium"))

    def test_engineer_keeps_ticket_model_and_effort(self):
        conf = {"model": "sonnet", "effort": "high"}
        row = {"model": "opus", "effort": "medium"}
        self.assertEqual(agent.resume_settings("engineer", row, conf), ("opus", "medium"))

    def test_engineer_without_a_recorded_choice_gets_the_default(self):
        conf = {"model": "sonnet", "effort": "high"}
        self.assertEqual(agent.resume_settings("engineer", {}, conf), ("sonnet", "high"))


if __name__ == "__main__":
    unittest.main()
