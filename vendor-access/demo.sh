#!/usr/bin/env bash
# vendor-access/demo.sh: a vendor fixes a customer's machine, on the
# customer's terms. Two organisations, each in a relay account of its own,
# run from one computer: each machine is a directory with its own HOME and
# nfltr config inside one temp directory (deleted on exit; your own nfltr
# config is never read):
#   customer: its root's machine, and site-1, which shares one service
#   vendor:   its root's machine, and eng-1, the engineer's
# Runs the released nfltr against
#   nfltr.xyz       (default: VENDOR_ACCESS_CODES=DIR holds two machine
#                    codes of each of two accounts, see README.md), or
#   a relay of your own, with two accounts (VENDOR_ACCESS_RELAY=own:
#                    nfltr-relay on 127.0.0.1, started here; the test's).
# Every line marked "ok" is a check this script made (exit 1 if not); the
# rows it names are those of nfltr's ten-minute demo, which nfltr's own
# test runs (docs/guides/access-demo.md in github.com/nfltr/nfltr).
# Needs bash, python3, perl and script(1). Works under bash 3.2.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MODE="${VENDOR_ACCESS_RELAY:-hosted}"
CODES="${VENDOR_ACCESS_CODES:-}"
FOR="${VENDOR_ACCESS_FOR:-30m}"     # the grant the customer approves
SHORT="${VENDOR_ACCESS_SHORT:-20}"  # seconds: the grant that is left to end by itself
BOUND=30                            # seconds: a revoke or a grant's end cuts an open session within this

T="$(mktemp -d "${TMPDIR:-/tmp}/vendor-access.XXXXXX")" && T="$(cd "${T}" && pwd -P)" || exit 1
chmod 700 "${T}"
PIDS=()
cleanup() {
	local p f
	for f in "${T}"/*/daemon.pid; do [[ -s "${f}" ]] && PIDS+=("$(cat "${f}")"); done
	for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "${p}" 2>/dev/null; done
	wait 2>/dev/null
	rm -rf "${T:?}"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

say() { printf '\n== %s\n' "$*"; }
ok() { printf '   ok: %s\n' "$*"; }
die() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
now() { perl -MTime::HiRes=time -e 'printf "%.1f\n", time'; }
since() { perl -e 'printf "%.1f\n", $ARGV[1] - $ARGV[0]' "$1" "$(now)"; }
within() { perl -e 'exit($ARGV[0] <= $ARGV[1] ? 0 : 1)' "$1" "$2"; }
TO=(perl -e 'alarm shift; exec @ARGV or exit 127') # "${TO[@]}" SECONDS CMD...: CMD under a time limit

for b in nfltr python3 perl script; do command -v "${b}" >/dev/null || die "${b} is not on PATH (nfltr: curl -fsSL https://nfltr.xyz/install.sh | sh -s -- --with relay)"; done
unset NFLTR_SERVER NFLTR_PROXY_URL NFLTR_RELAY_CERT_SHA256 GRPC_SERVER NFLTR_ORG_ROOT NFLTR_ORG_RECOVERY

# mach WHO: M, the env(1) prefix of machine WHO (its own HOME and nfltr
# config); on WHO CMD...: CMD as that machine. A process kept running is
# started as "${M[@]}" CMD &, so that $! is its own pid.
M=()
mach() { M=(env HOME="${T}/$1" NFLTR_CONFIG="${T}/$1/nfltr.json" XDG_STATE_HOME="${T}/$1/state" NFLTR_STATE_DIR="${T}/$1/state" PATH="${T}/shim:${PATH}"); }
on() {
	mach "$1"
	shift
	"${M[@]}" "$@"
}
# show WHO CMD...: print the command, run it, print what it printed. The
# temp directory reads as <tmp>. OUT holds the output, the exit status is CMD's.
OUT=""
show() {
	local w="$1" rc
	shift
	printf '[%s] $ %s\n' "${w}" "$*" | sed "s|${T}|<tmp>|g"
	OUT="$(on "${w}" "$@" 2>&1)"
	rc=$?
	[[ -z "${OUT}" ]] || printf '%s\n' "${OUT}" | sed -e "s|${T}|<tmp>|g" -e 's/^/    /'
	return "${rc}"
}
# typed WHO N CMD...: as show, at a terminal (script(1)), the root's
# passphrase typed N times at its prompts. The passphrase is random for this
# run, lives in this process only and is never printed.
PASS="$(python3 -c 'import secrets; print(secrets.token_urlsafe(18))')"
typed() {
	local w="$1" n="$2" rc i
	shift 2
	printf '[%s] $ %s      (the root passphrase typed at its prompt)\n' "${w}" "$*" | sed "s|${T}|<tmp>|g"
	if [[ "$(uname -s)" == Darwin ]]; then
		OUT="$(for i in $(seq "${n}"); do printf '%s\n' "${PASS}"; done | on "${w}" "${TO[@]}" 180 script -q /dev/null "$@" 2>&1)"
	else
		OUT="$(for i in $(seq "${n}"); do printf '%s\n' "${PASS}"; done | on "${w}" "${TO[@]}" 180 script -qec "$(printf '%q ' "$@")" /dev/null 2>&1)"
	fi
	rc=$?
	OUT="$(printf '%s\n' "${OUT}" | tr -d '\r\b' | sed 's/^\^D//' | grep -v -F -- "${PASS}")"
	printf '%s\n' "${OUT}" | sed -e "s|${T}|<tmp>|g" -e 's/^/    /'
	return "${rc}"
}

for m in customer-root site-1 vendor-root eng-1; do mkdir -p "${T}/${m}/state" && chmod 700 "${T}/${m}"; done
mkdir -p "${T}/shim" "${T}/log"
# nfltr org init keeps the organisation's issuer running as the machine's
# service (nfltr daemon install: a launchd job or a systemd unit). So that
# nothing is installed on this computer, the four machines get a stand-in
# service manager that runs the same command, nfltr up -c daemon.yaml, as a
# background process of this script.
cat >"${T}/shim/launchctl" <<'SHIM'
#!/bin/sh
dir="$(dirname "${NFLTR_CONFIG:?}")"
[ "$1" = --user ] && shift
case "$(basename "$0"):$1" in
launchctl:bootstrap | launchctl:kickstart | systemctl:restart)
	[ -s "${dir}/daemon.pid" ] && kill "$(cat "${dir}/daemon.pid")" 2>/dev/null
	(trap '' HUP && exec perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' nfltr up -c "${dir}/daemon.yaml") >>"${dir}/daemon.log" 2>&1 </dev/null &
	echo "$!" >"${dir}/daemon.pid" ;;
launchctl:bootout | systemctl:disable) [ -s "${dir}/daemon.pid" ] && kill "$(cat "${dir}/daemon.pid")" 2>/dev/null; rm -f "${dir}/daemon.pid" ;;
launchctl:print) kill -0 "$(cat "${dir}/daemon.pid" 2>/dev/null)" 2>/dev/null && echo "state = running" ;;
systemctl:is-active) kill -0 "$(cat "${dir}/daemon.pid" 2>/dev/null)" 2>/dev/null && echo active ;;
esac
SHIM
chmod +x "${T}/shim/launchctl"
ln -s launchctl "${T}/shim/systemctl" && ln -s launchctl "${T}/shim/loginctl"

say "the released nfltr, and the relay"
show eng-1 nfltr version || die "nfltr version"
on eng-1 nfltr access request --help 2>&1 | grep -F -- "-org" >/dev/null || die "a newer nfltr is needed for access request --org (nfltr update)"
if [[ "${MODE}" == own ]]; then
	command -v nfltr-relay >/dev/null || die "nfltr-relay is not on PATH (curl -fsSL https://nfltr.xyz/install.sh | sh -s -- --with relay)"
	ROOT=admin # your own relay names its first machine admin: here the customer's root's
	echo "[relay] \$ nfltr-relay serve --data-dir <tmp>/relay --listen 127.0.0.1 --grpc-port 0 --http-port 0 --metrics-port 0      (kept running)"
	nfltr-relay serve --data-dir "${T}/relay" --listen 127.0.0.1 --grpc-port 0 --http-port 0 --metrics-port 0 >"${T}/log/relay.log" 2>&1 </dev/null &
	PIDS+=("$!")
	for _ in $(seq 120); do [[ -s "${T}/relay/ports.json" && -s "${T}/relay/admin-enrol-code" ]] && grep -F "TLS certificate SHA-256" "${T}/log/relay.log" >/dev/null && break; sleep 0.5; done
	[[ -s "${T}/relay/admin-enrol-code" ]] || die "the relay did not start: $(tail -2 "${T}/log/relay.log")"
	echo "    your own relay, on this computer's loopback address only: the customer's account and the vendor's"
elif [[ "${MODE}" == hosted ]]; then
	ROOT=customer-root
	for m in customer-root site-1 vendor-root eng-1; do [[ -s "${CODES}/${m}.code" ]] || die "VENDOR_ACCESS_CODES: no ${m}.code in '${CODES}' (README.md: Add machine codes of two nfltr.xyz accounts, customer-root and site-1 of the customer's, vendor-root and eng-1 of the vendor's; VENDOR_ACCESS_RELAY=own runs a relay of your own instead)"; done
	echo "    nfltr.xyz: the customer's account and the vendor's"
else
	die "VENDOR_ACCESS_RELAY is own or hosted, not '${MODE}'"
fi

# enrol WHO NAME [ACCOUNT]: the machine's relay identity, by a single-use
# code read on stdin (never shown): its key is made in its own directory.
# On your own relay the code is of ACCOUNT, the name of that account's
# first machine; none: NAME is the first machine of a new account.
enrol() {
	printf '[%s] $ %s      (a single-use code on stdin)\n' "$1" "$([[ "${MODE}" == own ]] && echo "nfltr join --code-file -" || echo "nfltr login --machine $2 --code-file -")"
	if [[ "${MODE}" == hosted ]]; then
		on "$1" nfltr login --machine "$2" --code-file - <"${CODES}/$1.code" >"${T}/log/enrol-$1.log" 2>&1
	elif [[ "$2" == admin ]]; then
		nfltr-relay machines code --data-dir "${T}/relay" --code-file "${T}/relay/admin-enrol-code" 2>/dev/null | on "$1" nfltr join --code-file - >"${T}/log/enrol-$1.log" 2>&1
	else
		nfltr-relay machines code --data-dir "${T}/relay" --name "$2" ${3:+--account "$3"} 2>/dev/null | on "$1" nfltr join --code-file - >"${T}/log/enrol-$1.log" 2>&1
	fi
	[[ "${PIPESTATUS[${#PIPESTATUS[@]} - 1]}" == 0 && -s "${T}/$1/machine.key" ]] || die "$1 did not enrol at the relay: $(tail -1 "${T}/log/enrol-$1.log")"
}
# member ROOTWHO WHO NAME GROUP: the root's machine makes NAME's single-use
# code, NAME's machine joins the organisation with it (the code is never shown).
member() {
	printf '[%s] $ nfltr machines add %s --group %s      (prints a single-use code)\n[%s] $ nfltr join --code-file -      (that code on stdin)\n' "$1" "$3" "$4" "$2"
	on "$1" nfltr machines add "$3" --group "$4" 2>"${T}/log/add-$3.log" | on "$2" nfltr join --code-file - >"${T}/log/join-$3.log" 2>&1
	grep -F "enrolled as $3" "${T}/log/join-$3.log" | sed 's/^/    /' | grep . || die "$3 did not join: $(tail -1 "${T}/log/add-$3.log") $(tail -1 "${T}/log/join-$3.log")"
}
served() { for _ in $(seq 60); do on "$1" nfltr org status >/dev/null 2>&1 && return 0; sleep 1; done; return 1; }
orgid() { on "$1" nfltr org status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'; }

say "the customer: an organisation of its own, and one machine that shares one service"
enrol customer-root "${ROOT}"
typed customer-root 2 nfltr org init --root file --groups site --recovery-out "${T}/customer-root/recovery.key" || die "the customer's nfltr org init"
served customer-root || die "the customer's issuer does not serve: $(tail -2 "${T}/customer-root/daemon.log")"
enrol site-1 site-1 "${ROOT}"
member customer-root site-1 site-1 site
python3 "${HERE}/console.py" "${T}/console.port" >"${T}/log/console.log" 2>&1 &
PIDS+=("$!")
for _ in $(seq 40); do [[ -s "${T}/console.port" ]] && break; sleep 0.25; done
[[ -s "${T}/console.port" ]] || die "the console did not start: $(tail -1 "${T}/log/console.log")"
printf 'agent: site-1\nservices:\n  console: { tcp: %s, e2ee: true }\n' "$(cat "${T}/console.port")" >"${T}/site-1/up.yaml"
echo "[site-1] \$ cat up.yaml      (the console listens on 127.0.0.1 only)"
sed 's/^/    /' "${T}/site-1/up.yaml"
echo "[site-1] \$ nfltr up -c up.yaml      (kept running)"
mach site-1
"${M[@]}" nfltr up -c "${T}/site-1/up.yaml" >"${T}/log/up.log" 2>&1 </dev/null &
PIDS+=("$!")
for _ in $(seq 60); do grep -F "agent link connected" "${T}/log/up.log" >/dev/null && break; sleep 1; done
grep -F "agent link connected" "${T}/log/up.log" >/dev/null || die "site-1's nfltr up did not serve: $(tail -2 "${T}/log/up.log")"

say "the vendor: another organisation in another relay account, with its own root; eng-1 is its engineer's machine"
enrol vendor-root vendor-root
typed vendor-root 2 nfltr org init --root file --groups support --recovery-out "${T}/vendor-root/recovery.key" || die "the vendor's nfltr org init"
served vendor-root || die "the vendor's issuer does not serve: $(tail -2 "${T}/vendor-root/daemon.log")"
enrol eng-1 eng-1 vendor-root
member vendor-root eng-1 eng-1 support
CID="$(orgid customer-root)" VID="$(orgid vendor-root)"
[[ "${CID}" == o-* && "${VID}" == o-* && "${CID}" != "${VID}" ]] || die "two organisation ids expected: customer '${CID}', vendor '${VID}'"
ok "two organisations, each in its own relay account: the customer's is ${CID}, the vendor's ${VID}"

# ask LINE...: eng-1 opens one session to site-1/console, sends the lines, prints the answers.
ask() { printf '%s\n' "$@" | on eng-1 "${TO[@]}" 30 nfltr pipe site-1/console 2>"${T}/log/pipe.err"; }
say "before any approval"
echo "[eng-1] \$ echo status | nfltr pipe site-1/console"
ANS="$(ask status)" && die "the engineer reached site-1/console with no grant: ${ANS}"
sed -n 's/.*"message":"\([^"]*\)".*/    \1/p' "${T}/log/pipe.err"
ok "with no grant, the engineer's session is refused (rows 4, 21)"

say "the customer's root says who approves this service, the engineer asks, the customer approves"
typed customer-root 1 nfltr access approvers site-1/console "owner@${CID}.internal" || die "nfltr access approvers"
show eng-1 nfltr access request site-1/console --org "${CID}" --for "${FOR}" --reason TICKET-4821 || die "the engineer's request"
REQ="$(printf '%s\n' "${OUT}" | sed -n 's/^request \(r-[A-Za-z0-9_-]*\):.*/\1/p' | sed -n 1p)"
[[ -n "${REQ}" ]] || die "the request printed no id"
show customer-root nfltr access grants
printf '%s\n' "${OUT}" | grep -F -- "${REQ}: " | grep -F -- "${VID}" >/dev/null || die "the customer does not see request ${REQ} of organisation ${VID}"
ok "the customer sees who asks (the vendor's organisation), for which service, for how long and why (rows 5, 21)"
show customer-root nfltr access approve "${REQ}" --yes || die "the customer's approval"
GRANT="$(printf '%s\n' "${OUT}" | sed -n 's/.* approved: grant \([0-9a-f]*\),.*/\1/p')"
[[ -n "${GRANT}" ]] || die "the approval printed no grant"

say "the engineer works on site-1/console"
echo "[eng-1] \$ printf 'status\\nrestart pump-controller\\nstatus\\n' | nfltr pipe site-1/console"
for _ in $(seq "${BOUND}"); do ANS="$(ask status "restart pump-controller" status)" && break; sleep 1; done
printf '%s\n' "${ANS}" | sed 's/^/    /'
[[ "${ANS}" == *"pump-controller: OK"* ]] || die "the engineer's session on the grant: $(tail -1 "${T}/log/pipe.err")"
ok "on the customer's grant, the engineer's session reaches the one service it names (row 21)"

say "the customer's record"
show customer-root nfltr access log || die "nfltr access log reports a lost or altered record"
printf '%s\n' "${OUT}" | grep -F -- "grant ${REQ} by owner@${CID}.internal" | grep -F -- "${VID}" >/dev/null || die "the record does not name grant ${REQ}, its approver and organisation ${VID}"
ok "the customer's machines keep the record: when, the service, who, the grant, its approver, the vendor's organisation (rows 9, 21)"

# hold: eng-1 holds a session open (one answer read); held: it is still open.
hold() {
	rm -f "${T}/held.in" "${T}/held.out" && mkfifo "${T}/held.in"
	mach eng-1
	"${M[@]}" nfltr pipe site-1/console <"${T}/held.in" >"${T}/held.out" 2>"${T}/held.err" &
	HELD=$!
	PIDS+=("${HELD}")
	exec 8>"${T}/held.in"
	echo status >&8
	for _ in $(seq 60); do grep -F "pump-controller" "${T}/held.out" >/dev/null 2>&1 && return 0; sleep 0.5; done
	return 1
}
held() { kill -0 "${HELD}" 2>/dev/null; }
ends() { for _ in $(seq $(($1 * 5))); do held || break; sleep 0.2; done; exec 8>&-; ! held; } # SECONDS: the held session ends within them

say "the customer revokes while the engineer's session is open"
echo "[eng-1] \$ nfltr pipe site-1/console      (a session held open)"
hold || die "the engineer's held session did not open: $(tail -1 "${T}/held.err")"
show customer-root nfltr access revoke "${GRANT}" || die "the customer's revoke"
T0="$(now)"
ends "${BOUND}" || die "the engineer's session is still open ${BOUND} s after the revoke"
ok "the open session ended $(since "${T0}") s after the revoke (bound: ${BOUND} s) (rows 6, 21)"
echo "[eng-1] \$ echo status | nfltr pipe site-1/console"
ANS="$(ask status)" && die "the engineer reached site-1/console after the revoke: ${ANS}"
ok "after the revoke, a new session is refused (row 21)"

say "a grant ends on time: the engineer asks for ${SHORT} s, and nobody revokes"
show eng-1 nfltr access request site-1/console --org "${CID}" --for "${SHORT}s" --reason TICKET-4821-followup || die "the engineer's second request"
REQ2="$(printf '%s\n' "${OUT}" | sed -n 's/^request \(r-[A-Za-z0-9_-]*\):.*/\1/p' | sed -n 1p)"
show customer-root nfltr access approve "${REQ2}" --yes || die "the customer's second approval"
T0="$(now)"
echo "[eng-1] \$ nfltr pipe site-1/console      (a session held open)"
hold || die "the engineer's held session did not open: $(tail -1 "${T}/held.err")"
ends $((SHORT + BOUND)) || die "the engineer's session is still open ${BOUND} s after the grant's end"
E="$(since "${T0}")"
within $((SHORT - 3)) "${E}" || die "the session ended ${E} s after the approval, before the grant's ${SHORT} s"
ok "site-1 ended the open session ${E} s after the approval of a ${SHORT} s grant (row 21b)"
echo "[eng-1] \$ echo status | nfltr pipe site-1/console"
ANS="$(ask status)" && die "the engineer reached site-1/console after the grant ended: ${ANS}"
ok "after the grant's end, a new session is refused (row 21b); the ${FOR} grant above ends the same way"

say "the customer's record, at the end"
# ended LOG: LOG holds a session of site-1/console that ended each way. A
# machine sends its record at most every 30 s (nfltr access help), so
# the root's log is waited for up to that and an answer's time.
ended() { local e; for e in closed revoked expiry; do printf '%s\n' "$1" | grep -F "site-1/console" | grep -E " ${e} [a-z]+\$" >/dev/null || return 1; done; }
for _ in $(seq 45); do ended "$(on customer-root nfltr access log 2>/dev/null)" && break; sleep 1; done
show customer-root nfltr access log || die "nfltr access log reports a lost or altered record"
ended "${OUT}" || die "the record does not hold the three sessions, ended closed, revoked and expiry"
ok "three sessions, each with its grant, its approver and how it ended (rows 9, 21)"
[[ "${MODE}" == own ]] || echo "    (nfltr.xyz: the four machines stay in the two accounts; remove them in each dashboard, Fleet)"
printf '\nPASS: vendor-access (%s relay)\n' "${MODE}"
