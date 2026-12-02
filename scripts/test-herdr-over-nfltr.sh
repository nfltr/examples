#!/usr/bin/env bash
set -euo pipefail

# ── test-herdr-over-nfltr.sh ────────────────────────────────────────
# End-to-end test of herdr-over-nfltr (README.md there), on this host
# with no containers: a private relay on loopback and four machines, each
# a directory with its own HOME and nfltr config (root: the organisation's
# root and issuer; desk: herdr, herdr-core and a loopback-only sshd;
# laptop and teammate: clients). Released nfltr and nfltr-relay
# (install.sh; NFLTR_VERSION pins one), herdr v0.9.5 and herdr-core (hc)
# 0.1.23, all unmodified.
# (a) hc on the laptop adds desk with ssh through `nfltr forward desk/ssh`,
#     admitted by one rule; hc run, ls and attach across it; the rule
#     removed cuts hc's connection (timed).
# (b) a herdr pane served as an exec: service, one rule per pane; the
#     other pane refused; revoking the teammate's machine cuts the open
#     session (timed).
# Judged by exit codes (checks.jsonl); times in ${T}/timings.json.
# HERDR_OUT: the evidence directory (default: a new temp dir).
# Needs curl, python3, perl, script(1), ssh, ssh-keygen and /usr/sbin/sshd.
# ─────────────────────────────────────────────────────────────────────

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "${PROJECT_DIR}"
# shellcheck source=lib/enrol.sh
. scripts/lib/enrol.sh
# shellcheck source=lib/org.sh
. scripts/lib/org.sh
EX=herdr-over-nfltr
HERDR_VERSION=v0.9.5 HC_VERSION=0.1.23
# sha256 of herdr's v0.9.5 release assets (github.com/herdrdev/herdr)
herdr_sha() {
	case "$1" in
	linux-x86_64) echo 14d9e8bc8b4a9e0118d77c32266f76d461f09b40342eb23752960bd89f59929d ;;
	linux-aarch64) echo 17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c ;;
	macos-x86_64) echo 5fb0a908ec7f6745e3e245738b06bfad56c46391c391ab3c0955fbead01f1369 ;;
	macos-aarch64) echo fb77c2232a05a8035421382c894392f4174e4e38a18e48af3dd0290157c3a7e2 ;;
	esac
}
T="${HERDR_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/herdr.XXXXXX")}"
mkdir -p "${T}"
T="$(cd "${T}" && pwd -P)"
# herdr's and hc's sockets live under each machine's HOME: a unix socket's
# path holds at most 103 bytes, so a deep directory moves to a short one.
if [[ -z "${HERDR_OUT:-}" && $(printf '%s' "${T}/teammate/.config/herdr/herdr-client.sock" | wc -c) -gt 100 ]]; then
	rmdir "${T}"
	T="$(cd "$(mktemp -d /tmp/herdr.XXXXXX)" && pwd -P)"
fi
BIN="${T}/bin"
PIDS=()
: >"${T}/checks.jsonl"

say() { echo "── $*"; }
fail() { echo "FAIL: $* (evidence ${T})" >&2; exit 1; }
check() { # NAME CMD...: CMD's exit code is the check
	local name="$1" rc=0
	shift
	echo "== ${name}: $*" >>"${T}/checks.log"
	"$@" >>"${T}/checks.log" 2>&1 || rc=$?
	echo "{\"check\":\"${name}\",\"exit\":${rc}}" >>"${T}/checks.jsonl"
	echo "   ${name}: exit ${rc}"
}
refused() { ! "$@"; }
expect() { # WANT CMD...: exit 0 when CMD exits WANT
	local want="$1" rc=0
	shift
	"$@" || rc=$?
	[[ "${rc}" == "${want}" ]]
}
to() { # SECONDS CMD...: CMD under a time limit (CMD a program, or mach M PROGRAM...)
	local s="$1"
	shift
	[[ "$1" == mach ]] && set -- env $(machenv "$2") PATH="${BIN}:${PATH}" "${@:3}"
	perl -e 'alarm shift; exec @ARGV or exit 127' "${s}" "$@"
}
now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }
ms() { perl -e 'printf "%d\n", ($ARGV[1] - $ARGV[0]) * 1000' "$1" "$2"; }
freeport() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# mach M CMD...: CMD as machine M (its own HOME, nfltr config and temp dir)
mach() { env $(machenv "$1") PATH="${BIN}:${PATH}" "${@:2}"; }
machenv() { echo "HOME=${T}/$1 TMPDIR=${T}/$1/tmp XDG_RUNTIME_DIR=${T}/$1/tmp NFLTR_CONFIG=${T}/$1/nfltr.json"; }
bg() { # M LOG CMD...: CMD as machine M in the background (env execs it: $! is its pid), recorded
	env $(machenv "$1") PATH="${BIN}:${PATH}" "${@:3}" >"${T}/$2" 2>&1 </dev/null &
	PIDS+=("$!")
}
cleanup() {
	local p
	mach laptop hc server stop >/dev/null 2>&1 || true
	mach desk hc server stop >/dev/null 2>&1 || true
	mach desk herdr server stop >/dev/null 2>&1 || true
	for p in "${PIDS[@]+"${PIDS[@]}"}"; do kill "${p}" 2>/dev/null || true; done
	[[ -s "${T}/desk/ssh/sshd.pid" ]] && kill "$(cat "${T}/desk/ssh/sshd.pid")" 2>/dev/null || true
	[[ -s "${T}/root/serve.pid" ]] && kill "$(cat "${T}/root/serve.pid")" 2>/dev/null || true
	wait 2>/dev/null || true
}
trap cleanup EXIT

say "the README shows desk.yaml and the commands this script runs"
(cd "${EX}/test" && python3 -m unittest -q test_readme 2>&1) || fail "herdr-over-nfltr/test/test_readme.py"
for m in relay root desk laptop teammate; do mkdir -m 0700 -p "${T}/${m}/tmp"; done
mkdir -p "${BIN}"
case "$(uname -s)-$(uname -m)" in
Linux-x86_64 | Linux-amd64) hd=linux-x86_64 ;;
Linux-aarch64 | Linux-arm64) hd=linux-aarch64 ;;
Darwin-x86_64) hd=macos-x86_64 ;;
Darwin-arm64) hd=macos-aarch64 ;;
*) fail "no herdr build for $(uname -sm)" ;;
esac

say "nfltr and nfltr-relay (released), herdr ${HERDR_VERSION}, herdr-core ${HC_VERSION}"
curl -fsSL "${NFLTR_INSTALL_URL:-https://nfltr.xyz/install.sh}" |
	HOME="${T}/relay" TMPDIR="${T}/relay/tmp" NFLTR_INSTALL_DIR="${BIN}" sh -s -- --with relay >"${T}/install.log" 2>&1 || fail "nfltr install.sh"
curl -fsSL -o "${BIN}/herdr" "https://github.com/herdrdev/herdr/releases/download/${HERDR_VERSION}/herdr-${hd}" || fail "herdr download"
[[ "$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "${BIN}/herdr")" == "$(herdr_sha "${hd}")" ]] ||
	fail "herdr ${HERDR_VERSION}: sha256 differs from the pin"
chmod +x "${BIN}/herdr"
curl -fsSL https://releases.herdr.dev/core/install.sh |
	HOME="${T}/desk" TMPDIR="${T}/desk/tmp" HC_VERSION="${HC_VERSION}" HC_INSTALL_DIR="${BIN}" sh >>"${T}/install.log" 2>&1 || fail "herdr-core install.sh"
"${BIN}/nfltr" --version
mach desk herdr --version
mach desk hc --version

say "the relay (private, loopback only, TLS self-signed)"
RELAY_DATA="${T}/relay/data"
TCP_ENABLED=true RATELIMIT_ENABLED=false bg relay relay.log nfltr-relay serve --data-dir "${RELAY_DATA}" \
	--listen 127.0.0.1 --grpc-port 0 --http-port 0 --metrics-port 0 --tls-self-signed --tls-name 127.0.0.1 --agent-rate-limit 0
PIN="" GRPC="" HTTP=""
for _ in $(seq 60); do
	PIN="$(sed -n 's/^TLS certificate SHA-256: //p' "${T}/relay.log" | head -1)"
	[[ -s "${RELAY_DATA}/ports.json" && -n "${PIN}" ]] && break
	sleep 0.5
done
[[ "${PIN}" =~ ^[0-9a-f]{64}$ ]] || fail "no certificate fingerprint in the relay log"
port() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "${RELAY_DATA}/ports.json" "$1"; }
GRPC="$(port grpc-port)" HTTP="$(port proxy-port)"

say "the machines enrol at the relay; root makes the organisation, the others join it"
enrol_codegen() { mach relay nfltr-relay machines code --data-dir "${RELAY_DATA}" "$@"; }
login() { mach "$1" nfltr login --relay "127.0.0.1:${GRPC}" --proxy-url "https://127.0.0.1:${HTTP}" --cert-sha256 "${PIN}" --code-file - "${@:2}"; }
for m in root desk laptop teammate; do enrol "${m}" login "${m}" || fail "machine ${m} did not enrol"; done
org_owner() { mach root "$@"; }
org_init servers,team "${T}/root/recovery.key" || fail "nfltr org init"
org_serve || fail "the issuer (nfltr up on root)"
join() { org_token "$1" "$2" | mach "$1" nfltr org join --root "${ORG_ROOT}" --recovery "${ORG_REC}" --token-file - >>"${T}/join.log" 2>&1; }
join desk servers && join laptop team && join teammate team || fail "nfltr org join"
root_signs() { # CMD: an nfltr command at root's terminal, the root's passphrase typed once
	local out
	out="$(org_tty 1 "$1")"
	echo "${out}" >>"${T}/root-commands.log"
	case "${out}" in *Done.* | *[Rr]evoked*) return 0 ;; *) echo "${out}" | tail -3 >&2; return 1 ;; esac
}

say "desk: herdr with two panes, sshd on loopback, nfltr up"
SHELL=/bin/sh bg desk herdr-server.log herdr server # panes run sh: no shell setup in the test HOME
for _ in $(seq 40); do mach desk herdr workspace list >/dev/null 2>&1 && break; sleep 0.25; done
mach desk herdr workspace create --cwd "${T}/desk" --label agents >/dev/null || fail "herdr workspace create"
mach desk herdr pane split w1:p1 --direction right >/dev/null || fail "herdr pane split"
mach desk herdr pane list | grep -q '"w1:p2"' || fail "herdr has no pane w1:p2"
S="${T}/desk/ssh"
mkdir -m 0700 -p "${S}"
ssh-keygen -q -t ed25519 -N '' -C desk -f "${S}/host_ed25519"
ssh-keygen -q -t ed25519 -N '' -C laptop -f "${T}/laptop/id_ed25519"
cp "${T}/laptop/id_ed25519.pub" "${S}/authorized_keys"
SSH_PORT="$(freeport)"
# The session runs as the test's desk: its HOME (herdr-core's state) and PATH.
printf '#!/bin/sh\nexport %s PATH=%s:/usr/bin:/bin\nexec /bin/sh -c "$SSH_ORIGINAL_COMMAND"\n' \
	"$(machenv desk)" "${BIN}" >"${S}/session.sh"
chmod 0700 "${S}/session.sh"
sed -e "s|@PORT@|${SSH_PORT}|; s|@S@|${S}|g; s|@USER@|$(id -un)|" "${EX}/sshd_config" >"${S}/sshd_config"
# The test's key file may sit under /tmp (mode 1777), which StrictModes refuses.
printf 'StrictModes no\n' >>"${S}/sshd_config"
/usr/sbin/sshd -f "${S}/sshd_config" -E "${S}/sshd.log" || fail "sshd did not start"
sed "s/tcp: 2222/tcp: ${SSH_PORT}/" "${EX}/desk.yaml" >"${T}/desk/up.yaml"
bg desk desk-up.log nfltr up -c "${T}/desk/up.yaml"

say "laptop: nfltr forward desk/ssh on its loopback, ssh through it"
FWD_PORT="$(freeport)"
bg laptop forward.log nfltr forward desk/ssh --listen "127.0.0.1:${FWD_PORT}"
for _ in $(seq 60); do grep -q "listening" "${T}/forward.log" && break; sleep 0.5; done
sed -e "s|@PORT@|${FWD_PORT}|; s|@L@|${T}/laptop|g" "${EX}/ssh_config" >"${T}/laptop/ssh_config"
echo "desk $(cut -d' ' -f1,2 "${S}/host_ed25519.pub")" >"${T}/laptop/known_hosts"
dssh() { to 20 mach laptop ssh -F "${T}/laptop/ssh_config" desk "$@"; }
check "no rule: the laptop's ssh to desk is refused" refused dssh true
check "no rule: the teammate is refused pane1 (exit 10)" expect 10 to 20 mach teammate nfltr pipe desk/pane1 --open-timeout 10s </dev/null

say "root signs one rule per machine: laptop -> desk/ssh, teammate -> desk/pane1"
root_signs "nfltr access allow laptop desk/ssh" || fail "nfltr access allow laptop desk/ssh"
t0="$(now)"
for _ in $(seq 120); do dssh true 2>/dev/null && break; sleep 0.25; done
allow_ms="$(ms "${t0}" "$(now)")"
check "rule: ssh to desk through the forward" dssh true
root_signs "nfltr access allow teammate desk/pane1" || fail "nfltr access allow teammate desk/pane1"
root_signs "nfltr access allow teammate desk/watch1" || fail "nfltr access allow teammate desk/watch1"

say "(a) hc on the laptop: desk added over ssh through nfltr; run, ls, attach"
check "hc machine add desk --via ssh through nfltr" to 60 mach laptop hc machine add --via "ssh -F ${T}/laptop/ssh_config desk" --name desk --json
hc_run_ok() { [[ "$(to 30 mach laptop hc run --on desk 'echo hc-$((6*7))')" == *hc-42* ]]; }
check "hc run --on desk prints the remote output" hc_run_ok
to 30 mach laptop hc run --on desk --name ticker --bg 'while :; do echo tick-$(date +%s); sleep 1; done' >/dev/null || fail "hc run --bg"
hc_ls_ok() { to 20 mach laptop hc ls --json | grep -q '"desk/'; }
check "hc ls lists desk's terminal" hc_ls_ok
tty_run() { # SECONDS CMD...: CMD at a terminal (script(1)) for SECONDS, its output on stdout
	local s="$1"
	shift
	if [[ "$(uname -s)" == Darwin ]]; then
		sleep "${s}" | to $((s + 1)) mach laptop script -q /dev/null "$@" || true
	else
		sleep "${s}" | to $((s + 1)) mach laptop script -qec "$*" /dev/null || true
	fi
}
tty_run 4 hc attach desk/ticker >"${T}/attach.out" 2>&1
check "hc attach desk/ticker draws the remote terminal" grep -aq 'tick-[0-9]' "${T}/attach.out"

say "(a) root removes the laptop's rule: hc's ssh connection through nfltr is cut"
hc_ssh_pid() { ps -axo pid=,command= | grep -F "ssh -F ${T}/laptop/ssh_config desk" | grep -F connect | grep -v grep | awk '{print $1; exit}'; }
HC_SSH="$(hc_ssh_pid)"
[[ -n "${HC_SSH}" ]] || fail "hc holds no ssh connection to desk"
# A watcher stamps the moment the connection's ssh process is gone (it may
# go before the command returns): times from the command's start and return.
(for _ in $(seq 3000); do kill -0 "${HC_SSH}" 2>/dev/null || break; sleep 0.01; done; now >"${T}/hc-ssh.end") &
WATCH=$!
s0="$(now)"
root_signs "nfltr access remove laptop desk/ssh" || fail "nfltr access remove laptop desk/ssh"
r0="$(now)"
wait "${WATCH}" || true
check "rule removed: hc's open ssh connection ended" refused kill -0 "${HC_SSH}"
t1="$(cat "${T}/hc-ssh.end")"
remove_ms="$(ms "${s0}" "${t1}")" remove_ret_ms="$(ms "${r0}" "${t1}")"
echo "   rule removed -> hc's ssh connection gone: ${remove_ms} ms after the command started, ${remove_ret_ms} ms after it returned"
check "rule removed: a new ssh to desk is refused" refused dssh true
check "rule removed: hc run --on desk fails" refused hc_run_ok

say "(b) the teammate types into pane1 through nfltr pipe; pane2 stays closed"
P="${T}/teammate/probe"
mkdir -p "${P}"
bg teammate probe.log python3 "${EX}/test/pane_probe.py" "${P}" 'echo pane-$((6*7))' pane-42 -- nfltr pipe desk/pane1
for _ in $(seq 120); do [[ -e "${P}/ready" || -e "${P}/end" ]] && break; sleep 0.25; done
check "rule: the teammate's input ran in pane1 and its output came back" test -e "${P}/ready"
check "pane1 on desk shows what the teammate typed" sh -c "HOME='${T}/desk' TMPDIR='${T}/desk/tmp' XDG_RUNTIME_DIR='${T}/desk/tmp' '${BIN}/herdr' pane read w1:p1 | grep -q pane-42"
W="${T}/teammate/watch"
mkdir -p "${W}"
bg teammate watch.log python3 "${EX}/test/pane_probe.py" "${W}" 'echo watch-$((7*8))' pane-42 -- nfltr pipe desk/watch1
for _ in $(seq 120); do [[ -e "${W}/ready" || -e "${W}/end" ]] && break; sleep 0.25; done
check "watch1 (observe): the teammate sees pane1" test -e "${W}/ready"
sleep 2
check "watch1 (observe): what the teammate typed did not reach pane1" sh -c "! HOME='${T}/desk' TMPDIR='${T}/desk/tmp' XDG_RUNTIME_DIR='${T}/desk/tmp' '${BIN}/herdr' pane read w1:p1 | grep -q watch-56"
check "no rule for pane2: the teammate is refused (exit 10)" expect 10 to 20 mach teammate nfltr pipe desk/pane2 --open-timeout 10s </dev/null

say "(b) root revokes the teammate's machine: the open pane session is cut"
s0="$(now)"
root_signs "nfltr machines revoke teammate" || fail "nfltr machines revoke teammate"
r0="$(now)"
for _ in $(seq 300); do [[ -s "${P}/exit" ]] && break; sleep 0.1; done
check "revoked: the open pane session ended" test -s "${P}/end"
t1="$(cat "${P}/end" 2>/dev/null || now)"
revoke_ms="$(ms "${s0}" "${t1}")" revoke_ret_ms="$(ms "${r0}" "${t1}")"
echo "   machine revoked -> pane session ended: ${revoke_ms} ms after the command started, ${revoke_ret_ms} ms after it returned (nfltr pipe exit $(cat "${P}/exit" 2>/dev/null))"
check "revoked: the teammate's nfltr pipe exited 6 (reset)" grep -qx 6 "${P}/exit"
check "revoked: a new session from the teammate is refused" refused to 20 mach teammate nfltr pipe desk/pane1 --open-timeout 10s </dev/null
check "herdr's pane outlives the cut session" sh -c "HOME='${T}/desk' TMPDIR='${T}/desk/tmp' XDG_RUNTIME_DIR='${T}/desk/tmp' '${BIN}/herdr' pane list | grep -q '\"w1:p1\"'"

if command -v lsof >/dev/null; then
	lsof -nP -iTCP -sTCP:LISTEN -a -u "$(id -un)" 2>/dev/null >"${T}/listeners.txt" || true
	own() { # listeners of the processes this test started
		local p
		for p in "${PIDS[@]}" "$(cat "${S}/sshd.pid")" "$(cat "${T}/root/serve.pid")"; do awk -v p="${p}" '$2==p {print $9}' "${T}/listeners.txt"; done
	}
	own >"${T}/own-listeners.txt"
	check "every listener the test started is on loopback" sh -c "! grep -v -E '^(127\\.0\\.0\\.1|\\[::1\\]):' '${T}/own-listeners.txt'"
fi

# *_ms: from the command's start; *_after_return_ms: from its return (negative: before it)
printf '{"allow_ms":%s,"rule_removed_ssh_cut_ms":%s,"rule_removed_ssh_cut_after_return_ms":%s,"machine_revoked_pane_cut_ms":%s,"machine_revoked_pane_cut_after_return_ms":%s}\n' \
	"${allow_ms}" "${remove_ms}" "${remove_ret_ms}" "${revoke_ms}" "${revoke_ret_ms}" >"${T}/timings.json"
cat "${T}/timings.json"
if grep -qv '"exit":0}' "${T}/checks.jsonl"; then
	tail -n 30 "${T}/checks.log" >&2
	fail "$(grep -cv '"exit":0}' "${T}/checks.jsonl") check(s) failed"
fi
echo "PASS: ${EX}, $(wc -l <"${T}/checks.jsonl" | tr -d ' ') checks (evidence ${T})"
