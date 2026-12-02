#!/bin/sh
# stub_agent.sh: the test's stand-in for a coding agent in a herdr pane (no
# real agent CLI runs in a test): it answers each line typed into the pane.
while IFS= read -r line; do printf 'stub-agent: %s\n' "${line}"; done
