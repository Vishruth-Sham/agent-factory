"""the dashboard column that turns red when a session has waited on the human too long."""
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path

from support import BIN, HARNESS, HOOKS, LIB, ROOT

loader = SourceFileLoader("bin_status_you", str(BIN / "status"))
status = module_from_spec(spec_from_loader(loader.name, loader))
loader.exec_module(status)


class YouColumn(unittest.TestCase):
    def test_short_wait_is_plain(self):
        self.assertEqual(status.you_column("waiting for you", 3, 10, color=True), "needs you")

    def test_long_wait_is_red(self):
        self.assertEqual(status.you_column("waiting for you", 10, 10, color=True),
                         f"{status.RED}NEEDS YOU{status.PLAIN}")

    def test_no_colour_codes_when_piped(self):
        self.assertEqual(status.you_column("waiting for you", 60, 10, color=False), "NEEDS YOU")

    def test_other_states_are_blank_and_keep_the_width(self):
        self.assertEqual(status.you_column("idle", 60, 10, color=True), " " * 9)


if __name__ == "__main__":
    unittest.main()
