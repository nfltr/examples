"""The README shows desk.yaml and the commands the test runs.

EXAMPLE is the up file's lines and the commands of README.md; nfltr's
public herdr guide (its docs test) holds the same list, so the guide, this
README and the test script change together.
  python3 -m unittest -v test_readme   (in herdr-over-nfltr/test)
"""
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
EXAMPLE = [
    'agent: desk',
    'ssh:   { tcp: 2222, e2ee: true }',
    'pane1: { exec: [herdr, terminal, session, control, "w1:p1"], e2ee: true }',
    'pane2: { exec: [herdr, terminal, session, control, "w1:p2"], e2ee: true }',
    'watch1: { exec: [herdr, terminal, session, observe, "w1:p1"], e2ee: true }',
    'nfltr up -c desk.yaml',
    'nfltr access allow laptop desk/ssh',
    'nfltr access allow teammate desk/pane1',
    'nfltr access allow teammate desk/watch1',
    'nfltr forward desk/ssh --listen 127.0.0.1:2200',
    'hc machine add --via "ssh -F ssh_config desk" --name desk',
    'hc run --on desk "echo hello from desk"',
    'hc run --on desk --name ticker --bg "while :; do date; sleep 1; done"',
    'hc ls',
    'hc attach desk/ticker',
    'nfltr pipe desk/pane1 | ./pane-view',
    'nfltr pipe desk/watch1 | ./pane-view',
    'nfltr access remove laptop desk/ssh',
    'nfltr machines revoke teammate',
]
# What the test script runs for each command (its paths and ports are its own).
SCRIPT = [
    'nfltr up -c "${T}/desk/up.yaml"',
    'nfltr access allow laptop desk/ssh',
    'nfltr access allow teammate desk/pane1',
    'nfltr access allow teammate desk/watch1',
    'nfltr forward desk/ssh --listen "127.0.0.1:${FWD_PORT}"',
    'hc machine add --via "ssh -F ${T}/laptop/ssh_config desk" --name desk',
    'hc run --on desk',
    'hc ls',
    'hc attach desk/ticker',
    'nfltr pipe desk/pane1',
    'nfltr pipe desk/watch1',
    'nfltr access remove laptop desk/ssh',
    'nfltr machines revoke teammate',
    # the guide's topologies 3, 4, 6 and 7
    'nfltr machines revoke coord',
    'nfltr access allow desk1 desk2/pane1',
    'nfltr serve watch1 --agent desk-share --exec --address --address-file',
    '--new-address',
    'nfltr access approvers desk/pane1 ana@example.com',
    'nfltr access request desk/pane1 --org',
    'nfltr access approve',
    'nfltr access revoke',
]


def read(*p):
    with open(os.path.join(HERE, *p)) as f:
        return f.read()


class ReadmeTest(unittest.TestCase):
    def test_readme_shows_the_example(self):
        readme = read("..", "README.md")
        for line in EXAMPLE:
            self.assertIn(line, readme)

    def test_desk_yaml_is_the_readme_up_file(self):
        desk = read("..", "desk.yaml")
        for line in EXAMPLE[:5]:
            self.assertIn(line, desk)

    def test_script_runs_the_commands(self):
        script = read("..", "..", "scripts", "test-herdr-over-nfltr.sh")
        for frag in SCRIPT:
            self.assertIn(frag, script)


if __name__ == "__main__":
    unittest.main()
