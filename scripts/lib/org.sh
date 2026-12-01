# scripts/lib/org.sh: an organisation for a test harness, made with the
# shipped commands (https://nfltr.xyz/docs): the file root
# (`nfltr org init --root file`, its passphrase random per run and typed at
# its terminal prompts through script(1)), the issuer (`nfltr up` with no config file),
# one single-use token per machine (`nfltr org token`), redeemed by
# `nfltr org join` on that machine, and the access rules (`nfltr access
# allow`, signed the same way).
#
# Source it, then define where the owner's nfltr runs (configured for the
# harness's relay; stdin passed through):
#   org_owner CMD...       run CMD at the owner
# and call:
#   org_init GROUPS RECOVERY_PATH   ORG_ROOT, ORG_REC: the fingerprints a machine joins with
#   org_serve                       the issuer, detached (its log and pid beside
#                                   RECOVERY_PATH: serve.log, serve.pid)
#   org_token NAME GROUP            prints NAME's token (GROUP: comma separated)
#   org_allow WHO WHERE/SERVICE     the access rule letting WHO use the service
# An organisation machine's name is its account machine's name: each machine
# that joins as NAME enrols at the relay as NAME (scripts/lib/enrol.sh), and
# a machine reaches another machine's service as <machine name>/<service>.
# A machine joins with the token on stdin, never argv:
#   org_token web db | <on the machine> nfltr org join --root "$ORG_ROOT" --recovery "$ORG_REC" --token-file -
# script(1) is util-linux's (Debian: bsdutils; Alpine: util-linux-misc) or
# macOS's; the owner's place must have one.

ORG_ROOT="" ORG_REC="" ORG_DIR="" ORG_PASS=""

org_tty() { # N CMD: CMD at the owner's terminal (script(1)), the root's passphrase typed N times
    local i
    if [ "$(org_owner uname -s)" = Darwin ]; then
        for i in $(seq "$1"); do printf '%s\n' "${ORG_PASS}"; done | org_owner script -q /dev/null sh -c "$2" 2>&1 | tr -d '\r'
    else
        for i in $(seq "$1"); do printf '%s\n' "${ORG_PASS}"; done | org_owner script -qec "$2" /dev/null 2>&1 | tr -d '\r'
    fi
}

org_init() { # GROUPS RECOVERY_PATH
    local out
    ORG_PASS="$(openssl rand -hex 16)"
    ORG_DIR="$(dirname "$2")"
    out="$(org_tty 4 "nfltr org init --root file --groups $1 --recovery-out $2")" || true
    # The fingerprints: nfltr org status's root and recovery lines (org init
    # prints none since the release that installs the daemon; status exits 1
    # until the issuer serves, and prints them all the same).
    out="${out}
$(org_owner nfltr org status 2>&1)"
    ORG_ROOT="$(printf '%s\n' "${out}" | awk '$1=="root" {print $2; exit}')"
    ORG_REC="$(printf '%s\n' "${out}" | awk '$1=="recovery" {print $2; exit}')"
    case "${ORG_ROOT}:${ORG_REC}" in
    sha256:*:sha256:*) export ORG_ROOT ORG_REC ;;
    *) echo "org_init: nfltr org init printed no fingerprints: $(printf '%s\n' "${out}" | tail -3)" >&2; return 1 ;;
    esac
}

# org_allow WHO WHERE/SERVICE: the access rule that lets WHO use the service
# (nfltr access allow, one root signature; the issuer must be serving). A
# service in organisation mode admits a client only by such a rule.
org_allow() {
    local out
    out="$(org_tty 1 "nfltr access allow '$1' '$2'")"
    case "${out}" in
    *Done.*) return 0 ;;
    *) echo "org_allow $1 $2: $(printf '%s\n' "${out}" | tail -3)" >&2; return 1 ;;
    esac
}

org_serve() {
    local _
    # nfltr up with no config file (none in ORG_DIR) serves the issuer alone.
    org_owner sh -c "(cd '${ORG_DIR}' && exec nfltr up >'${ORG_DIR}/serve.log' 2>&1 </dev/null) & echo \$! >'${ORG_DIR}/serve.pid'" || return 1
    for _ in $(seq 60); do
        org_owner grep -q "serving enrolments" "${ORG_DIR}/serve.log" 2>/dev/null && return 0
        sleep 0.5
    done
    echo "org_serve: the issuer never served: $(org_owner tail -3 "${ORG_DIR}/serve.log" 2>&1)" >&2
    return 1
}

org_token() { org_owner nfltr org token --name "$1" --group "$2"; }

