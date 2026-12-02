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
# The guide's other topologies (nfltr web/docs/guides/herdr.md#topologies):
# (c) 3, a fleet: desk1..3 each serve ssh and herdr panes; one rule per
#     desk for the coordinator, whose hc adds all three through nfltr
#     forwards and runs on each; revoking the coordinator's machine cuts
#     the three hc connections (each timed).
# (d) 4, agents to agents: desk1 may reach desk2/pane1 (a stub agent in
#     the pane answers); desk2 has no rule for desk1/pane1 and is refused.
# (e) 6, outside the organisation: `nfltr serve ... --address` (nf1) of an
#     observe pane, reached by a machine in no organisation and with no
#     account, --max-sessions and --session-timeout checked; a revoked
#     machine holding a copy still gets in; --new-address refuses the old.
# (f) 7, a vendor: a second organisation (vendor) whose engineer asks the
#     customer's organisation for desk/pane1 (nfltr access request --org);
#     a person the root named approves (signed in at a test IdP); the
#     session is recorded on the customer's side; the approver's revoke
#     cuts it (timed).
# Judged by exit codes (checks.jsonl); times in ${T}/timings.json.
# HERDR_OUT: the evidence directory (default: a new temp dir).
# Needs curl, python3, perl, script(1), ssh, ssh-keygen, /usr/sbin/sshd and Go
# (the test IdP, herdr-over-nfltr/test/idp).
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
	local p m
	mach laptop hc server stop >/dev/null 2>&1 || true
	mach desk hc server stop >/dev/null 2>&1 || true
	mach desk herdr server stop >/dev/null 2>&1 || true
	for m in coord desk1 desk2 desk3; do mach "${m}" hc server stop >/dev/null 2>&1 || true; done
	for m in desk1 desk2 desk3; do
		mach "${m}" herdr server stop >/dev/null 2>&1 || true
		[[ -s "${T}/${m}/ssh/sshd.pid" ]] && kill "$(cat "${T}/${m}/ssh/sshd.pid")" 2>/dev/null || true
	done
	[[ -s "${T}/vroot/serve.pid" ]] && kill "$(cat "${T}/vroot/serve.pid")" 2>/dev/null || true
	for p in "${PIDS[@]+"${PIDS[@]}"}"; do kill "${p}" 2>/dev/null || true; done
	[[ -s "${T}/desk/ssh/sshd.pid" ]] && kill "$(cat "${T}/desk/ssh/sshd.pid")" 2>/dev/null || true
	[[ -s "${T}/root/serve.pid" ]] && kill "$(cat "${T}/root/serve.pid")" 2>/dev/null || true
	wait 2>/dev/null || true
}
trap cleanup EXIT

say "the README shows desk.yaml and the commands this script runs"
(cd "${EX}/test" && python3 -m unittest -q test_readme 2>&1) || fail "herdr-over-nfltr/test/test_readme.py"
for m in relay root desk laptop teammate desk1 desk2 desk3 coord out vroot eng ana; do mkdir -m 0700 -p "${T}/${m}/tmp"; done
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
# A fixed HTTPS port: the relay serves nf1 addresses (topology 6) only then.
TCP_ENABLED=true RATELIMIT_ENABLED=false bg relay relay.log nfltr-relay serve --data-dir "${RELAY_DATA}" \
	--listen 127.0.0.1 --grpc-port 0 --http-port "$(freeport)" --metrics-port 0 --tls-self-signed --tls-name 127.0.0.1 --agent-rate-limit 0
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
for m in root desk laptop teammate desk1 desk2 desk3 coord vroot eng ana; do enrol "${m}" login "${m}" || fail "machine ${m} did not enrol"; done
org_owner() { mach root "$@"; }
org_init servers,team "${T}/root/recovery.key" || fail "nfltr org init"
org_serve || fail "the issuer (nfltr up on root)"
join() { org_token "$1" "$2" | mach "$1" nfltr org join --root "${ORG_ROOT}" --recovery "${ORG_REC}" --token-file - >>"${T}/join.log" 2>&1; }
join desk servers && join laptop team && join teammate team || fail "nfltr org join"
for m in desk1 desk2 desk3; do join "${m}" servers || fail "nfltr org join (${m})"; done
join coord team || fail "nfltr org join (coord)"
root_signs() { # CMD: one of nfltr's commands at root's terminal, the root's passphrase typed once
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

# ── the guide's other topologies ─────────────────────────────────────
# probe M DIR TEXT EXPECT CMD...: pane_probe.py as machine M in the
# background (DIR: its state), until EXPECT shows or the session ends (60 s)
probe() {
	local m="$1" d="$2"
	mkdir -p "${d}"
	bg "${m}" "$(basename "${d}").log" python3 "${EX}/test/pane_probe.py" "${d}" "$3" "$4" -- "${@:5}"
	for _ in $(seq 240); do [[ -e "${d}/ready" || -e "${d}/end" ]] && break; sleep 0.25; done
}
# cut_ms DIR START: ms from START to the end of DIR's session (waits up to 60 s)
cut_ms() {
	for _ in $(seq 600); do [[ -s "$1/exit" ]] && break; sleep 0.1; done
	ms "$2" "$(cat "$1/end" 2>/dev/null || now)"
}
TOPO_TIMES=""

say "(c) topology 3: desk1..3 each run herdr and serve ssh and panes; one rule per desk for coord"
# desk_up M: as desk above, as agent M; its sshd takes coord's key
ssh-keygen -q -t ed25519 -N '' -C coord -f "${T}/coord/id_ed25519"
: >"${T}/coord/ssh_config" && : >"${T}/coord/known_hosts"
desk_up() {
	local m="$1" s="${T}/$1/ssh" port
	SHELL=/bin/sh bg "${m}" "${m}-herdr-server.log" herdr server
	for _ in $(seq 40); do mach "${m}" herdr workspace list >/dev/null 2>&1 && break; sleep 0.25; done
	mach "${m}" herdr workspace create --cwd "${T}/${m}" --label agents >/dev/null || fail "${m}: herdr workspace create"
	mkdir -m 0700 -p "${s}"
	ssh-keygen -q -t ed25519 -N '' -C "${m}" -f "${s}/host_ed25519"
	cp "${T}/coord/id_ed25519.pub" "${s}/authorized_keys"
	port="$(freeport)"
	printf '#!/bin/sh\nexport %s PATH=%s:/usr/bin:/bin\nexec /bin/sh -c "$SSH_ORIGINAL_COMMAND"\n' "$(machenv "${m}")" "${BIN}" >"${s}/session.sh"
	chmod 0700 "${s}/session.sh"
	sed -e "s|@PORT@|${port}|; s|@S@|${s}|g; s|@USER@|$(id -un)|" "${EX}/sshd_config" >"${s}/sshd_config"
	printf 'StrictModes no\n' >>"${s}/sshd_config"
	/usr/sbin/sshd -f "${s}/sshd_config" -E "${s}/sshd.log" || fail "${m}: sshd did not start"
	sed -e "s/tcp: 2222/tcp: ${port}/" -e "s/^agent: desk$/agent: ${m}/" "${EX}/desk.yaml" >"${T}/${m}/up.yaml"
	bg "${m}" "${m}-up.log" nfltr up -c "${T}/${m}/up.yaml"
	# coord: nfltr forward M/ssh on its loopback, an ssh_config entry M for it
	port="$(freeport)"
	bg coord "coord-forward-${m}.log" nfltr forward "${m}/ssh" --listen "127.0.0.1:${port}"
	for _ in $(seq 60); do grep -q "listening" "${T}/coord-forward-${m}.log" && break; sleep 0.5; done
	sed -e "s|@PORT@|${port}|; s|@L@|${T}/coord|g; s|desk$|${m}|" "${EX}/ssh_config" >>"${T}/coord/ssh_config"
	echo "${m} $(cut -d' ' -f1,2 "${s}/host_ed25519.pub")" >>"${T}/coord/known_hosts"
}
DESKS="desk1 desk2 desk3"
for m in ${DESKS}; do desk_up "${m}"; done
cssh() { to 20 mach coord ssh -F "${T}/coord/ssh_config" "$@"; }
check "(c) no rule: coord's ssh to desk1 is refused" refused cssh desk1 true
for m in ${DESKS}; do root_signs "nfltr access allow coord ${m}/ssh" || fail "nfltr access allow coord ${m}/ssh"; done
for m in ${DESKS}; do for _ in $(seq 120); do cssh "${m}" true 2>/dev/null && break; sleep 0.25; done; done
hc_on() { [[ "$(to 30 mach "$1" hc run --on "$2" 'echo hc-$((6*7))')" == *hc-42* ]]; }
for m in ${DESKS}; do
	check "(c) coord: hc machine add ${m} through nfltr" to 60 mach coord hc machine add --via "ssh -F ${T}/coord/ssh_config ${m}" --name "${m}" --json
	check "(c) coord: hc run --on ${m} prints the remote output" hc_on coord "${m}"
	to 30 mach coord hc run --on "${m}" --name "job-${m}" --bg 'while :; do sleep 1; done' >/dev/null || fail "hc run --on ${m} --bg"
done
mach coord hc ls --json >"${T}/coord-hc-ls.json" 2>&1 || true
for m in ${DESKS}; do check "(c) coord: hc ls lists job-${m} on ${m}" grep -q "\"address\":\"${m}/[^\"]*\",[^}]*\"name\":\"job-${m}\"" "${T}/coord-hc-ls.json"; done

say "(c) root revokes coord's machine: its hc connections to all three desks are cut"
for m in ${DESKS}; do
	p="$(ps -axo pid=,command= | grep -F "ssh -F ${T}/coord/ssh_config ${m} " | grep -F connect | grep -v grep | awk '{print $1; exit}')"
	[[ -n "${p}" ]] || fail "coord's hc holds no ssh connection to ${m}"
	echo "${p}" >"${T}/coord-${m}.pid"
	(for _ in $(seq 6000); do kill -0 "${p}" 2>/dev/null || break; sleep 0.01; done; now >"${T}/coord-${m}.end") &
	echo "$!" >"${T}/coord-${m}.watch"
done
s0="$(now)"
root_signs "nfltr machines revoke coord" || fail "nfltr machines revoke coord"
r0="$(now)"
for m in ${DESKS}; do
	wait "$(cat "${T}/coord-${m}.watch")" || true
	check "(c) coord revoked: hc's connection to ${m} ended" refused kill -0 "$(cat "${T}/coord-${m}.pid")"
	t1="$(cat "${T}/coord-${m}.end")"
	echo "   coord revoked -> hc's connection to ${m} gone: $(ms "${s0}" "${t1}") ms after the command started, $(ms "${r0}" "${t1}") ms after it returned"
	TOPO_TIMES="${TOPO_TIMES}\"coord_revoked_${m}_cut_ms\":$(ms "${s0}" "${t1}"),\"coord_revoked_${m}_cut_after_return_ms\":$(ms "${r0}" "${t1}"),"
	check "(c) coord revoked: hc run --on ${m} fails" refused hc_on coord "${m}"
done

say "(d) topology 4: desk1 may reach desk2/pane1, where a stub agent runs; desk2 has no rule for desk1"
mach desk2 herdr pane run w1:p1 "sh ${PROJECT_DIR}/${EX}/test/stub_agent.sh" >/dev/null || fail "herdr pane run (desk2)"
check "(d) no rule yet: desk1 is refused desk2/pane1 (exit 10)" expect 10 to 20 mach desk1 nfltr pipe desk2/pane1 --open-timeout 10s </dev/null
root_signs "nfltr access allow desk1 desk2/pane1" || fail "nfltr access allow desk1 desk2/pane1"
# (what is awaited has no space: a frame may draw a space as a cursor move)
probe desk1 "${T}/desk1/a2a" 'review-42' 'stub-agent-review-42' nfltr pipe desk2/pane1
check "(d) desk1 -> desk2/pane1: the stub agent in the pane answered" test -e "${T}/desk1/a2a/ready"
check "(d) desk2 -> desk1/pane1, no rule: refused (exit 10)" expect 10 to 20 mach desk2 nfltr pipe desk1/pane1 --open-timeout 10s </dev/null

say "(e) topology 6: desk serves watch1 under an nf1 address; a machine in no organisation, no account, reaches it"
SHARE_TIMEOUT=8
# The guide's command: its own agent name (desk's nfltr up holds the agent
# desk), --max-sessions 1 (the default) and a short --session-timeout.
share() { # N EXTRA-FLAGS...
	bg desk "share$1.log" nfltr serve watch1 --agent desk-share --exec --address --address-file "${T}/desk/watch1.addr" "${@:2}" \
		--max-sessions 1 --session-timeout "${SHARE_TIMEOUT}s" -- herdr terminal session observe w1:p1
	SHARE_PID="$!"
	for _ in $(seq 120); do [[ -s "${T}/desk/watch1.addr" ]] && break; sleep 0.25; done
	[[ -s "${T}/desk/watch1.addr" ]] || fail "nfltr serve --address wrote no address file: $(tail -2 "${T}/share$1.log")"
}
share 1
install -m 0600 "${T}/desk/watch1.addr" "${T}/out/watch1.addr"
install -m 0600 "${T}/desk/watch1.addr" "${T}/teammate/watch1.addr" # a copy held by a machine of the organisation
rm -f "${T}/desk/watch1.addr"
opipe() { env HOME="${T}/out" TMPDIR="${T}/out/tmp" NFLTR_CONFIG="${T}/out/nfltr.json" NFLTR_RELAY_CERT_SHA256="${PIN}" PATH="${BIN}:${PATH}" "$@"; }
probe_out() { # DIR ADDRFILE: an observe session from out through the address
	mkdir -p "$1"
	opipe python3 "${EX}/test/pane_probe.py" "$1" 'echo out-1' pane-42 -- nfltr pipe --address-file "$2" >"$1.log" 2>&1 </dev/null &
	PIDS+=("$!")
	for _ in $(seq 240); do [[ -e "$1/ready" || -e "$1/end" ]] && break; sleep 0.25; done
}
check "(e) out has no config file (no account, no organisation)" test ! -e "${T}/out/nfltr.json"
probe_out "${T}/out/s1" "${T}/out/watch1.addr"
t_open="$(now)"
check "(e) out reaches watch1 by the address and sees pane1" test -e "${T}/out/s1/ready"
probe_out "${T}/out/s2" "${T}/out/watch1.addr"
check "(e) --max-sessions 1: a second session while the first is open sees nothing" test ! -e "${T}/out/s2/ready"
share_ms="$(cut_ms "${T}/out/s1" "${t_open}")"
echo "   --session-timeout ${SHARE_TIMEOUT}s: the session ended ${share_ms} ms after it showed the pane"
check "(e) --session-timeout ${SHARE_TIMEOUT}s ends the session (within $((SHARE_TIMEOUT + 5)) s)" test "${share_ms}" -le $(((SHARE_TIMEOUT + 5) * 1000))
TOPO_TIMES="${TOPO_TIMES}\"nf1_session_timeout_${SHARE_TIMEOUT}s_ms\":${share_ms},"
for _ in $(seq 100); do [[ -s "${T}/out/s2/exit" ]] && break; sleep 0.1; done
echo "   the second session's nfltr pipe exited $(cat "${T}/out/s2/exit" 2>/dev/null): $(tail -1 "${T}/out/s2.log")"
mkdir -p "${T}/teammate/s3"
mach teammate python3 "${EX}/test/pane_probe.py" "${T}/teammate/s3" 'echo tm-1' pane-42 -- nfltr pipe --address-file "${T}/teammate/watch1.addr" >"${T}/teammate/s3.log" 2>&1 </dev/null &
PIDS+=("$!")
for _ in $(seq 240); do [[ -e "${T}/teammate/s3/ready" || -e "${T}/teammate/s3/end" ]] && break; sleep 0.25; done
check "(e) the revoked teammate machine still gets in with its copy of the address" test -e "${T}/teammate/s3/ready"
for _ in $(seq $(((SHARE_TIMEOUT + 5) * 10))); do [[ -s "${T}/teammate/s3/exit" ]] && break; sleep 0.1; done
say "(e) desk serves watch1 again with --new-address: the old address is refused, the new one works"
kill "${SHARE_PID}" 2>/dev/null || true
wait "${SHARE_PID}" 2>/dev/null || true
share 2 --new-address
install -m 0600 "${T}/desk/watch1.addr" "${T}/out/watch1.new.addr"
check "(e) --new-address: a different address" refused cmp -s "${T}/out/watch1.addr" "${T}/out/watch1.new.addr"
check "(e) --new-address: the old address is refused" refused to 30 env HOME="${T}/out" NFLTR_CONFIG="${T}/out/nfltr.json" NFLTR_RELAY_CERT_SHA256="${PIN}" "${BIN}/nfltr" pipe --address-file "${T}/out/watch1.addr" </dev/null
probe_out "${T}/out/s4" "${T}/out/watch1.new.addr"
check "(e) --new-address: the new address works" test -e "${T}/out/s4/ready"
kill "${SHARE_PID}" 2>/dev/null || true

say "(f) topology 7: a vendor's organisation; its engineer asks the customer's organisation for desk/pane1"
SAVED_ORG=("${ORG_ROOT}" "${ORG_REC}" "${ORG_DIR}" "${ORG_PASS}")
org_owner() { mach vroot "$@"; }
org_init vendor "${T}/vroot/recovery.key" || fail "nfltr org init (vendor)"
org_serve || fail "the vendor's issuer (nfltr up on vroot)"
org_token eng vendor | mach eng nfltr org join --root "${ORG_ROOT}" --recovery "${ORG_REC}" --token-file - >>"${T}/join.log" 2>&1 || fail "nfltr org join (eng, vendor)"
VID="$(mach vroot nfltr org status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')"
org_owner() { mach root "$@"; }
ORG_ROOT="${SAVED_ORG[0]}" ORG_REC="${SAVED_ORG[1]}" ORG_DIR="${SAVED_ORG[2]}" ORG_PASS="${SAVED_ORG[3]}"
CID="$(mach root nfltr org status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')"
check "(f) two organisations: the vendor's id differs from the customer's" test "${VID}" != "${CID}"
# The approver at the customer is a person (ana), who joins by signing in
# at an IdP: the test's (herdr-over-nfltr/test/idp), whose browser just
# follows the redirect.
go build -o "${BIN}/idp" "./${EX}/test/idp" || fail "go build the test IdP"
mkdir -p "${T}/ana/browser"
for b in open xdg-open; do printf '#!/bin/sh\nexec curl -fsSL -o /dev/null "$1"\n' >"${T}/ana/browser/${b}" && chmod +x "${T}/ana/browser/${b}"; done
bg ana idp.log idp ana@example.com
for _ in $(seq 40); do grep -q '^http://127.0.0.1:' "${T}/idp.log" && break; sleep 0.25; done
IDP_URL="$(head -1 "${T}/idp.log")"
org_tty 1 "nfltr people invite ana@example.com --sign-in ${IDP_URL} --client-id nfltr-cli --group team --out ${T}/root/ana.invite" >>"${T}/root-commands.log"
[[ -s "${T}/root/ana.invite" ]] || fail "nfltr people invite ana: $(tail -3 "${T}/root-commands.log")"
env $(machenv ana) PATH="${T}/ana/browser:${BIN}:${PATH}" nfltr join --invite-file - <"${T}/root/ana.invite" >>"${T}/join.log" 2>&1 || fail "ana: nfltr join: $(tail -2 "${T}/join.log")"
out="$(org_tty 1 "nfltr access approvers desk/pane1 ana@example.com")"
echo "${out}" >>"${T}/root-commands.log"
[[ "${out}" == *"approved by ana@example.com"* ]] || fail "nfltr access approvers desk/pane1 ana@example.com: $(echo "${out}" | tail -2)"
# (the engineer's own machine refuses first: desk is no machine of the vendor's organisation)
check "(f) no grant: the vendor's engineer does not reach desk/pane1" refused to 20 mach eng nfltr pipe desk/pane1 --open-timeout 10s </dev/null
mach eng nfltr access request desk/pane1 --org "${CID}" --for 1h --reason VENDOR-1 >"${T}/eng-request.out" 2>&1 || fail "eng: nfltr access request --org: $(tail -2 "${T}/eng-request.out")"
REQ="$(sed -n 's/^request \(r-[A-Za-z0-9_-]*\):.*/\1/p' "${T}/eng-request.out" | head -1)"
[[ -n "${REQ}" ]] || fail "eng's request printed no id: $(cat "${T}/eng-request.out")"
mach ana nfltr access grants >"${T}/ana-grants.out" 2>&1 || true
check "(f) ana sees the vendor's request, naming the vendor's organisation" sh -c "grep -F -- '${REQ}: ' '${T}/ana-grants.out' | grep -qF -- '${VID}'"
mach ana nfltr access approve "${REQ}" --yes >"${T}/ana-approve.out" 2>&1 || fail "ana: nfltr access approve: $(tail -2 "${T}/ana-approve.out")"
GRANT="$(sed -n 's/.* approved: grant \([0-9a-f]*\),.*/\1/p' "${T}/ana-approve.out")"
[[ -n "${GRANT}" ]] || fail "no grant in: $(cat "${T}/ana-approve.out")"
probe eng "${T}/eng/pane" 'echo vendor-$((6*9))' vendor-54 nfltr pipe desk/pane1
check "(f) the vendor's engineer types into desk/pane1 on the grant" test -e "${T}/eng/pane/ready"
mach root nfltr access log >"${T}/root-access-log.out" 2>&1 || true
check "(f) the customer's record names the grant, its approver and the vendor's organisation" sh -c "grep -F -- 'grant ${REQ} by ana@example.com' '${T}/root-access-log.out' | grep -qF -- '${VID}'"
s0="$(now)"
mach ana nfltr access revoke "${GRANT}" >"${T}/ana-revoke.out" 2>&1 || fail "ana: nfltr access revoke: $(tail -2 "${T}/ana-revoke.out")"
r0="$(now)"
check "(f) grant revoked: the engineer's open session ended" sh -c "for i in \$(seq 600); do [ -s '${T}/eng/pane/end' ] && exit 0; sleep 0.1; done; exit 1"
t1="$(cat "${T}/eng/pane/end" 2>/dev/null || now)"
echo "   grant revoked -> the vendor's pane session ended: $(ms "${s0}" "${t1}") ms after the command started, $(ms "${r0}" "${t1}") ms after it returned (nfltr pipe exit $(cat "${T}/eng/pane/exit" 2>/dev/null))"
TOPO_TIMES="${TOPO_TIMES}\"vendor_grant_revoked_cut_ms\":$(ms "${s0}" "${t1}"),\"vendor_grant_revoked_cut_after_return_ms\":$(ms "${r0}" "${t1}")"
check "(f) grant revoked: a new session from the engineer is refused" refused to 20 mach eng nfltr pipe desk/pane1 --open-timeout 10s </dev/null

if command -v lsof >/dev/null; then
	lsof -nP -iTCP -sTCP:LISTEN -a -u "$(id -un)" 2>/dev/null >"${T}/listeners.txt" || true
	own() { # listeners of the processes this test started
		local p
		for p in "${PIDS[@]}" "$(cat "${S}/sshd.pid")" "$(cat "${T}/root/serve.pid")" "$(cat "${T}/vroot/serve.pid")" \
			"$(cat "${T}/desk1/ssh/sshd.pid")" "$(cat "${T}/desk2/ssh/sshd.pid")" "$(cat "${T}/desk3/ssh/sshd.pid")"; do awk -v p="${p}" '$2==p {print $9}' "${T}/listeners.txt"; done
	}
	own >"${T}/own-listeners.txt"
	check "every listener the test started is on loopback" sh -c "! grep -v -E '^(127\\.0\\.0\\.1|\\[::1\\]):' '${T}/own-listeners.txt'"
fi

# *_ms: from the command's start; *_after_return_ms: from its return (negative: before it)
printf '{"allow_ms":%s,"rule_removed_ssh_cut_ms":%s,"rule_removed_ssh_cut_after_return_ms":%s,"machine_revoked_pane_cut_ms":%s,"machine_revoked_pane_cut_after_return_ms":%s,%s}\n' \
	"${allow_ms}" "${remove_ms}" "${remove_ret_ms}" "${revoke_ms}" "${revoke_ret_ms}" "${TOPO_TIMES}" >"${T}/timings.json"
cat "${T}/timings.json"
if grep -qv '"exit":0}' "${T}/checks.jsonl"; then
	tail -n 30 "${T}/checks.log" >&2
	fail "$(grep -cv '"exit":0}' "${T}/checks.jsonl") check(s) failed"
fi
echo "PASS: ${EX}, $(wc -l <"${T}/checks.jsonl" | tr -d ' ') checks (evidence ${T})"
