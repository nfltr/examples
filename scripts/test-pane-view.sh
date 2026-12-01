#!/usr/bin/env bash
set -euo pipefail

# ── test-pane-view.sh ───────────────────────────────────────────────
# Unit tests of pane-view (README.md there): herdr's frame stream drawn,
# watch mode sends nothing, --type sends keys as terminal.input. Needs
# python3 only (no docker, no relay, no herdr).
# ─────────────────────────────────────────────────────────────────────

cd "$(dirname "$0")/../pane-view"
python3 -m unittest -v test_pane_view
