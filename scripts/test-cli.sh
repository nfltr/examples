#!/usr/bin/env bash
# scripts/test-cli.sh: every nfltr command line the examples name exists in
# the released nfltr (NFLTR_VERSION pins one): scripts/check_cli.py against
# the release's --help. Linux host; NFLTR_CLI_BIN=DIR checks DIR's binaries
# instead (a Mac's own install).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/release.sh
bin="${NFLTR_CLI_BIN:-}"
if [[ -z "${bin}" ]]; then
	bin="$(mktemp -d "${TMPDIR:-/tmp}/cli.XXXXXX")"
	trap 'rm -rf "${bin:?}"' EXIT
	case "$(uname -m)" in x86_64 | amd64) arch=amd64 ;; *) arch=arm64 ;; esac
	release_bins "${bin}" "${arch}" || { echo "FAIL: released nfltr" >&2; exit 1; }
fi
"${bin}/nfltr" version
python3 -I scripts/check_cli.py "${bin}"
