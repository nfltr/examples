#!/usr/bin/env bash
# scripts/test-vendor-access.sh: vendor-access/demo.sh on this host against
# the released nfltr and nfltr-relay (install.sh; NFLTR_VERSION pins one;
# VENDOR_ACCESS_BIN=DIR uses DIR's binaries instead), a relay of your own
# on loopback with two accounts (VENDOR_ACCESS_RELAY=own), never nfltr.xyz. Checks: the demo exits 0; it prints no join code, enrolment
# code or key; it leaves no process and no file behind; and the committed
# transcript.txt makes the same checks, in the same order, as this run.
# Needs curl, python3, perl and script(1).
set -euo pipefail
cd "$(dirname "$0")/.."
W="$(mktemp -d "${TMPDIR:-/tmp}/vendor-access-test.XXXXXX")" && W="$(cd "${W}" && pwd -P)"
trap 'rm -rf "${W:?}"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
bin="${VENDOR_ACCESS_BIN:-}"
if [[ -z "${bin}" ]]; then
	bin="${W}/bin"
	mkdir -p "${W}/home" "${W}/dl"
	curl -fsSL "${NFLTR_INSTALL_URL:-https://nfltr.xyz/install.sh}" |
		HOME="${W}/home" TMPDIR="${W}/dl" NFLTR_INSTALL_DIR="${bin}" sh -s -- --with relay >"${W}/install.log" 2>&1 || fail "nfltr install.sh: $(tail -2 "${W}/install.log")"
fi
mkdir "${W}/tmp"
PATH="${bin}:${PATH}" TMPDIR="${W}/tmp" VENDOR_ACCESS_RELAY=own bash vendor-access/demo.sh >"${W}/out.txt" 2>&1 || { cat "${W}/out.txt"; fail "vendor-access/demo.sh"; }
cat "${W}/out.txt"
! grep -n -E 'nfltr-join-v1\.|enr_[A-Za-z0-9]|PRIVATE KEY|[Pp]assphrase: *[^ ]' "${W}/out.txt" || fail "the demo printed a code, a key or a passphrase"
[[ -z "$(ls -A "${W}/tmp")" ]] || fail "the demo left files behind: $(ls -A "${W}/tmp")"
sleep 1
! pgrep -fl "${W}/tmp/" || fail "the demo left a process behind"
# the checks, without what differs between runs (ids, times)
checks() { grep -E '^(== |   ok: )' "$1" | sed -E 's/o-[a-z2-7]{26}/o-…/g; s/[0-9]+(\.[0-9]+)? s /N s /g'; }
diff <(checks vendor-access/transcript.txt) <(checks "${W}/out.txt") || fail "vendor-access/transcript.txt differs from this run: record it again (README.md)"
echo "PASS: vendor-access"
