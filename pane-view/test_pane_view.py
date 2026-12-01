# Copyright 2026 The nfltr Authors
# SPDX-License-Identifier: Apache-2.0
"""Tests for pane-view: python3 -m unittest test_pane_view (in this directory)."""
import base64
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
VIEW = os.path.join(HERE, "pane-view")


def frame(text):
    return json.dumps({"type": "terminal.frame", "seq": 1, "encoding": "ansi",
                       "bytes": base64.b64encode(text.encode()).decode()}) + "\n"


class PaneViewTest(unittest.TestCase):
    def test_watch_draws_frames_and_ignores_the_rest(self):
        stream = frame("hello ") + "not json\n" + frame("pane") + \
            json.dumps({"type": "terminal.closed", "reason": "detached"}) + "\n"
        out = subprocess.run([sys.executable, VIEW], input=stream.encode(),
                             capture_output=True, check=True).stdout
        self.assertEqual(out, b"hello pane\r\n[pane closed: detached]\r\n[stream ended]\r\n")

    def test_watch_takes_no_command(self):
        # watch only reads stdin and runs nothing: a stray argument is an error, not a command
        r = subprocess.run([sys.executable, VIEW, "nfltr"], capture_output=True)
        self.assertNotEqual(r.returncode, 0)

    def test_type_sends_keys_as_terminal_input_and_stops_at_ctrl_bracket(self):
        with tempfile.TemporaryDirectory() as d:
            got = os.path.join(d, "got")
            # the "session": records what it is sent, and answers with one frame
            fake = ("import sys\n"
                    "sys.stdout.write(%r); sys.stdout.flush()\n"
                    "open(%r, 'w').write(sys.stdin.read())\n") % (frame("ready"), got)
            r = subprocess.run([sys.executable, VIEW, "--type", "--", sys.executable, "-c", fake],
                               input=b"fix calc.py\r\x1dnever sent", capture_output=True, timeout=10)
            self.assertIn(b"ready", r.stdout)
            with open(got) as f:
                lines = f.read().splitlines()
        self.assertEqual(len(lines), 1)
        msg = json.loads(lines[0])
        self.assertEqual(msg["type"], "terminal.input")
        self.assertEqual(base64.b64decode(msg["bytes"]), b"fix calc.py\r")

    def test_type_ends_when_the_session_ends_while_no_key_is_typed(self):
        # a revoke or the pane's end closes the stream: pane-view exits without waiting for a key
        p = subprocess.Popen([sys.executable, VIEW, "--type", "--", sys.executable, "-c", "print(%r)" % frame("x")],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        try:
            out = p.stdout.read()  # stdin stays open: no key, no EOF
            self.assertEqual(p.wait(timeout=10), 0)
        finally:
            p.stdin.close()
        self.assertTrue(out.endswith(b"[stream ended]\r\n"))


if __name__ == "__main__":
    unittest.main()
