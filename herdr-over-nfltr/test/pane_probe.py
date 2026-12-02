#!/usr/bin/env python3
"""pane_probe: one herdr pane session through `nfltr pipe`, for the test.

  pane_probe.py STATE_DIR TEXT EXPECT -- nfltr pipe desk/pane1

Runs the command, sends TEXT and Enter to the pane as one herdr
terminal.input message, and draws nothing: it decodes the pane's
terminal.frame messages until EXPECT shows, then writes STATE_DIR/ready.
It keeps reading until the stream ends and writes STATE_DIR/end (the
wall-clock time of the end), STATE_DIR/screen (the bytes drawn)
and STATE_DIR/exit (the command's exit code).
Exits 0 when EXPECT showed, 1 otherwise.
"""
import base64
import json
import os
import subprocess
import sys
import time


def main():
    state, text, expect = sys.argv[1:4]
    cmd = sys.argv[sys.argv.index("--") + 1:]
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    msg = {"type": "terminal.input", "bytes": base64.b64encode(text.encode() + b"\r").decode()}
    p.stdin.write((json.dumps(msg) + "\n").encode())
    p.stdin.flush()
    seen, screen = False, b""
    for line in p.stdout:
        try:
            m = json.loads(line)
        except ValueError:
            continue
        if m.get("type") == "terminal.frame":
            screen += base64.b64decode(m.get("bytes", ""))
            if not seen and expect.encode() in screen:
                seen = True
                open(os.path.join(state, "ready"), "w").close()
    end = time.time()
    rc = p.wait()
    with open(os.path.join(state, "end"), "w") as f:
        f.write("%.3f\n" % end)
    with open(os.path.join(state, "screen"), "wb") as f:
        f.write(screen)
    with open(os.path.join(state, "exit"), "w") as f:
        f.write("%d\n" % rc)
    return 0 if seen else 1


if __name__ == "__main__":
    sys.exit(main())
