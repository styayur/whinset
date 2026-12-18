"""Isolated replay of the inline workflow. No network or live mutations."""
import json
import os
from pathlib import Path
import subprocess
import textwrap
import unittest
from unittest.mock import patch

SOURCE = (Path(__file__).resolve().parents[1] / ".github/workflows/native-automerge.yml").read_text()
CODE = textwrap.dedent(SOURCE.split("<< 'PY'\n")[1].rsplit("\n          PY", 1)[0])
ENV = dict(AUTHOR_ID="324560549", AUTHOR_LOGIN="styayur", HEAD_REPO="a/b", BASE_REPO="a/b",
           DRAFT="false", HEAD_SHA="old", BASE_REF="main", PR_NUMBER="1")
PR = dict(state="open", draft=False, auto_merge=None, changed_files=1,
          head=dict(sha="old", repo=dict(full_name="a/b")), base=dict(ref="main", sha="b"),
          user=dict(id=324560549, login="styayur"))
FILES = [[dict(filename="README.md")]]
RACE = "expected head oid does not match the current head oid"


class Replay(unittest.TestCase):
    def replay(self, replies, writes=0, status=0):
        def fake(args, **kwargs):
            data = replies.pop(0)
            if isinstance(data, str):
                self.assertEqual(args[-2:], ["--match-head-commit", "old"])
                return subprocess.CompletedProcess(args, int(bool(data)), "", data)
            self.assertEqual(args[1], "api")
            return subprocess.CompletedProcess(args, 0, json.dumps(data), "")

        code = 0
        with patch.dict(os.environ, ENV, clear=True), patch("subprocess.run", side_effect=fake) as run:
            try:
                exec(CODE, {})
            except SystemExit as exc:
                code = exc.code
        self.assertEqual(code, status)
        self.assertFalse(replies)
        self.assertEqual(sum(c.args[0][1] == "pr" for c in run.call_args_list), writes)

    def test_superseded(self):
        new = dict(PR, head=dict(PR["head"], sha="new"))
        self.replay([PR, FILES, new])
        self.replay([PR, FILES, PR, RACE, new], 1)

    def test_terminal(self):
        for change in [dict(state="closed"), dict(draft=True), dict(auto_merge={})]:
            self.replay([dict(PR, **change)])

    def test_retry(self):
        attempt = [PR, FILES, PR, RACE, PR]
        self.replay(attempt + [PR, FILES, PR, ""], 2)
        self.replay(attempt * 2, 2, "Repeated PR changes or head mismatch")
        self.replay(attempt + [PR, [[dict(filename="x", previous_filename="CODEOWNERS")]]], 1)

    def test_denied(self):
        self.replay([PR, FILES, PR, "forbidden"], 1, 1)
        self.replay([PR, []], 0, "Incomplete file evidence")


if __name__ == "__main__":
    unittest.main()
